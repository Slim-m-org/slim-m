// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The HTTP accept loop, with the limits `axum::serve` leaves off.
//!
//! A peer that opens a socket and sends nothing, or trickles a request head,
//! is dropped after [`HEADER_READ_TIMEOUT`], which on HTTP/1 also bounds how
//! long a keep-alive connection may sit idle between requests. Request bodies,
//! response bodies and upgraded WebSockets are outside that timer, so a large
//! upload or a long-lived socket is never cut by it. A peer that stops reading
//! a response is dropped after [`WRITE_STALL_TIMEOUT`] without progress, which
//! frees the file handle a streamed download holds. Live connections are
//! capped at [`MAX_CONNECTIONS`]; past it the loop stops accepting and the
//! kernel backlog holds new peers until a slot frees. A response runs at most
//! [`UNSENT_BYTES`] ahead of its peer in the kernel and [`BUFFERED_BYTES`] in
//! hyper, so a slow download holds a few hundred KiB, not megabytes; the
//! measurements are in docs/internals.md, "Slow downloads".

mod listener;
mod stopping;
mod write_stall;

use std::convert::Infallible;
use std::future::Future;
use std::net::SocketAddr;
use std::sync::Arc;
use std::time::Duration;

use axum::Router;
use axum::extract::ConnectInfo;
use axum::extract::Request;
use hyper::body::Incoming;
use hyper::server::conn::http1;
use hyper_util::rt::{TokioIo, TokioTimer};
use hyper_util::service::TowerToHyperService;
use tokio::sync::{Semaphore, watch};
use tower::ServiceExt;
use write_stall::WriteStall;

pub(crate) use listener::{Listener, Stream};
pub(crate) use stopping::MaybeStopping;
use stopping::Stopping;

use crate::sleep::visit;
use crate::sleep::work::{self, Connection, Link};
use crate::sleep::{Door, Next};

/// How long a peer has to deliver a request head; it also closes idle keep-alive
/// sockets, so it stays above proxy upstream idle times (Traefik 90 s) to avoid 502s.
pub const HEADER_READ_TIMEOUT: Duration = Duration::from_secs(150);

/// How long a response write may make no progress before the connection is dropped.
pub const WRITE_STALL_TIMEOUT: Duration = Duration::from_secs(60);

/// How long open requests get to finish once shutdown starts; inside a container's default stop grace.
pub const DRAIN_TIMEOUT: Duration = Duration::from_secs(8);

/// How long a stop waits for its live sockets to say goodbye; the pushes come after them.
const GOODBYES_TIMEOUT: Duration = Duration::from_millis(1500);

/// The most connections served at once.
pub const MAX_CONNECTIONS: usize = 8192;

/// Response bytes a connection may queue in the kernel unsent; unbounded, a slow
/// reader's send buffer grows to the `tcp_wmem` ceiling (4 MiB by default).
const UNSENT_BYTES: u32 = 128 * 1024;

/// Response bytes hyper buffers ahead of the socket; its default is about 400 KiB.
const BUFFERED_BYTES: usize = 64 * 1024;

/// Why the accept loop came to its end.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Ended {
    Shutdown,
    /// Nobody was here and the server wants to sleep; see [`crate::sleep`].
    Asleep,
}

/// Serves `app` on `listener` until `shutdown` resolves or somebody at `door` may close it, then
/// lets open requests finish.
pub(crate) async fn serve(
    listener: Listener,
    app: Router,
    ends: (Door, impl Future<Output = ()>, impl Future<Output = ()>),
    max_connections: usize,
) -> std::io::Result<Ended> {
    serve_with_limits(
        listener,
        app,
        ends,
        Limits {
            header_timeout: HEADER_READ_TIMEOUT,
            write_timeout: WRITE_STALL_TIMEOUT,
            max_connections,
            drain_timeout: DRAIN_TIMEOUT,
        },
    )
    .await
}

/// The timeouts and connection cap one accept loop runs under.
#[derive(Clone, Copy)]
pub struct Limits {
    pub header_timeout: Duration,
    pub write_timeout: Duration,
    pub max_connections: usize,
    pub drain_timeout: Duration,
}

/// [`serve_with_limits`] for a server that never sleeps, as a test of stopping runs one.
pub async fn serve_without_sleep(
    listener: tokio::net::TcpListener,
    app: Router,
    (shutdown, last): (impl Future<Output = ()>, impl Future<Output = ()>),
    limits: Limits,
) -> std::io::Result<()> {
    let ends = (Door::shut(), shutdown, last);
    serve_with_limits(listener.into(), app, ends, limits)
        .await
        .map(|_| ())
}

pub(crate) async fn serve_with_limits(
    listener: Listener,
    app: Router,
    (mut door, shutdown, last): (Door, impl Future<Output = ()>, impl Future<Output = ()>),
    limits: Limits,
) -> std::io::Result<Ended> {
    let Limits {
        header_timeout,
        write_timeout,
        max_connections,
        drain_timeout,
    } = limits;
    let slots = Arc::new(Semaphore::new(max_connections));
    let (stopping, _) = watch::channel(false);
    // Apart from `stopping`: a server that falls asleep still has its sockets to leave to the door.
    let (goodbye, _) = watch::channel(false);
    tokio::pin!(shutdown);
    let ended = loop {
        let permit = tokio::select! {
            permit = slots.clone().acquire_owned() => permit.expect("the semaphore is never closed"),
            () = &mut shutdown => break Ended::Shutdown,
        };
        let (stream, peer) = tokio::select! {
            accepted = listener.accept() => match accepted {
                Ok(pair) => pair,
                Err(error) => {
                    tracing::warn!(%error, "accepting a connection failed");
                    tokio::time::sleep(Duration::from_secs(1)).await;
                    continue;
                }
            },
            ask = door.asked() => match ask.settle(&listener) {
                Next::Close => break Ended::Asleep,
                Next::Serve(stream, peer) => (stream, peer),
                Next::Go => continue,
            },
            () = &mut shutdown => break Ended::Shutdown,
        };
        let here = work::connection();
        let link = listener.is_from_door(peer).then(|| here.link());
        let told = Stopping::new(goodbye.subscribe());
        let stopping = stopping.subscribe();
        let app = app.clone();
        tokio::spawn(async move {
            let _slot = permit;
            let served = serve_connection(
                (stream, here),
                (peer, link, told),
                app,
                (header_timeout, write_timeout),
                stopping,
            );
            if let Err(error) = served.await {
                tracing::debug!(%error, %peer, "connection ended with an error");
            }
        });
    };
    // Closed first, so a connection that arrives while draining is refused instead of left hanging.
    drop(listener);
    stopping.send_replace(true);
    goodbye.send_replace(ended == Ended::Shutdown);
    let drained = async {
        // Every connection task holds one slot until it ends.
        let _ = slots.acquire_many(max_connections as u32).await;
        // A live socket has no slot any more, but holds on to this until it said goodbye.
        if ended == Ended::Shutdown {
            // One whose app reads no more sits in a write that takes far longer than the stop has.
            let _ = tokio::time::timeout(GOODBYES_TIMEOUT, goodbye.closed()).await;
        }
        crate::http::finish_writes::all_finished().await;
        // Only now, since each of those may have made something of it.
        last.await;
    };
    if tokio::time::timeout(drain_timeout, drained).await.is_err() {
        tracing::warn!("open requests or pushes were still running at the shutdown deadline");
    }
    Ok(ended)
}

async fn serve_connection(
    (stream, here): (Stream, Connection),
    (peer, link, told): (SocketAddr, Option<Link>, Stopping),
    app: Router,
    (header_timeout, write_timeout): (Duration, Duration),
    mut stopping: watch::Receiver<bool>,
) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    let service = tower::service_fn(move |mut request: Request<Incoming>| {
        request.extensions_mut().insert(ConnectInfo(peer));
        request.extensions_mut().insert(told.clone());
        let (app, link) = (app.clone(), link.clone());
        async move {
            let Some(link) = link else {
                return app.oneshot(request).await;
            };
            request.extensions_mut().insert(link.clone());
            visit::answered(link, request, |request| app.oneshot(request)).await
        }
    });
    let service = TowerToHyperService::new(service.map_err(|never: Infallible| match never {}));
    cap_unsent(&stream);
    let connection = http1::Builder::new()
        .timer(TokioTimer::new())
        .header_read_timeout(header_timeout)
        .max_buf_size(BUFFERED_BYTES)
        .serve_connection(
            TokioIo::new(WriteStall::new(stream, write_timeout).counted(here)),
            service,
        )
        .with_upgrades();
    tokio::pin!(connection);
    loop {
        tokio::select! {
            result = connection.as_mut() => return result.map_err(Into::into),
            _ = stopping.changed() => connection.as_mut().graceful_shutdown(),
        }
    }
}

/// Caps the bytes the kernel queues unsent on `stream`; past it a write waits for the peer to read.
#[cfg(target_os = "linux")]
fn cap_unsent(stream: &Stream) {
    let Stream::Tcp(stream) = stream else {
        return;
    };
    if let Err(error) = socket2::SockRef::from(stream).set_tcp_notsent_lowat(UNSENT_BYTES) {
        tracing::debug!(%error, "could not cap a connection's unsent bytes");
    }
}

#[cfg(not(target_os = "linux"))]
fn cap_unsent(_stream: &Stream) {}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use axum::routing::{get, post};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::{TcpListener, TcpSocket, TcpStream};

    use super::*;

    async fn start(header_timeout: Duration, max: usize) -> SocketAddr {
        start_with(Limits {
            header_timeout,
            write_timeout: Duration::from_secs(60),
            max_connections: max,
            drain_timeout: Duration::from_secs(5),
        })
        .await
    }

    async fn start_with(limits: Limits) -> SocketAddr {
        let app = Router::new()
            .route("/ok", get(|| async { "ok" }))
            .route("/ws", get(socket))
            .route(
                "/peer",
                get(|ConnectInfo(peer): ConnectInfo<SocketAddr>| async move { peer.to_string() }),
            )
            .route("/endless", get(|| async { endless(Arc::default()) }))
            .route(
                "/echo",
                post(|body: String| async move { body.len().to_string() }),
            );
        serve_app(app, limits).await
    }

    async fn serve_app(app: Router, limits: Limits) -> SocketAddr {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            let never = std::future::pending::<()>();
            let ends = (Door::shut(), never, std::future::ready(()));
            let _ = serve_with_limits(listener.into(), app, ends, limits).await;
        });
        addr
    }

    /// An endless body that counts the bytes the server has taken from it into `taken`.
    fn endless(taken: Arc<AtomicUsize>) -> axum::response::Response {
        let chunks = futures_util::stream::repeat_with(move || {
            taken.fetch_add(64 * 1024, Ordering::Relaxed);
            Ok::<_, std::convert::Infallible>(axum::body::Bytes::from(vec![0u8; 64 * 1024]))
        });
        axum::response::Response::new(axum::body::Body::from_stream(chunks))
    }

    async fn until_steady(count: &AtomicUsize) -> usize {
        let mut last = 0;
        for _ in 0..50 {
            tokio::time::sleep(Duration::from_millis(200)).await;
            let now = count.load(Ordering::Relaxed);
            if now > 0 && now == last {
                return now;
            }
            last = now;
        }
        panic!("the count never settled: {last}");
    }

    async fn socket(upgrade: axum::extract::WebSocketUpgrade) -> axum::response::Response {
        upgrade.on_upgrade(|mut ws| async move {
            while let Some(Ok(message)) = ws.recv().await {
                if ws.send(message).await.is_err() {
                    break;
                }
            }
        })
    }

    async fn read_to_end(stream: &mut TcpStream) -> String {
        let mut out = Vec::new();
        let _ = stream.read_to_end(&mut out).await;
        String::from_utf8_lossy(&out).into_owned()
    }

    #[tokio::test]
    async fn a_client_that_never_finishes_its_headers_is_dropped() {
        let addr = start(Duration::from_millis(300), 8).await;
        let mut slow = TcpStream::connect(addr).await.unwrap();
        slow.write_all(b"GET /ok HTTP/1.1\r\nHost: x\r\n")
            .await
            .unwrap();
        let dropped = tokio::time::timeout(Duration::from_secs(5), read_to_end(&mut slow)).await;
        assert!(dropped.is_ok(), "the half-sent head was never cut off");
    }

    #[tokio::test]
    async fn a_body_slower_than_the_header_timeout_is_not_cut() {
        let addr = start(Duration::from_millis(300), 8).await;
        let mut upload = TcpStream::connect(addr).await.unwrap();
        upload
            .write_all(b"POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 6\r\nConnection: close\r\n\r\nabc")
            .await
            .unwrap();
        tokio::time::sleep(Duration::from_millis(900)).await;
        upload.write_all(b"def").await.unwrap();
        let reply = read_to_end(&mut upload).await;
        assert!(reply.starts_with("HTTP/1.1 200"), "{reply}");
        assert!(reply.ends_with('6'), "{reply}");
    }

    #[tokio::test]
    async fn connections_past_the_cap_wait_for_a_free_slot() {
        let addr = start(Duration::from_secs(30), 1).await;
        let mut first = TcpStream::connect(addr).await.unwrap();
        first
            .write_all(b"GET /ok HTTP/1.1\r\nHost: x\r\n\r\n")
            .await
            .unwrap();
        let mut buf = [0u8; 64];
        assert!(first.read(&mut buf).await.unwrap() > 0);

        let mut second = TcpStream::connect(addr).await.unwrap();
        second
            .write_all(b"GET /ok HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
            .await
            .unwrap();
        let held = tokio::time::timeout(Duration::from_millis(400), second.read(&mut buf)).await;
        assert!(held.is_err(), "a second connection was served past the cap");

        drop(first);
        let reply = tokio::time::timeout(Duration::from_secs(5), read_to_end(&mut second)).await;
        assert!(reply.unwrap().starts_with("HTTP/1.1 200"));
    }

    #[tokio::test]
    async fn an_upgraded_socket_outlives_the_header_timeout_and_peers_are_visible() {
        let addr = start(Duration::from_millis(300), 8).await;
        let mut stream = TcpStream::connect(addr).await.unwrap();
        let head = "GET /ws HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n";
        stream.write_all(head.as_bytes()).await.unwrap();
        let mut buf = [0u8; 512];
        let n = stream.read(&mut buf).await.unwrap();
        let head = String::from_utf8_lossy(&buf[..n]).into_owned();
        assert!(head.starts_with("HTTP/1.1 101"), "{head}");
        tokio::time::sleep(Duration::from_millis(900)).await;
        // A masked text frame "hi".
        stream
            .write_all(&[0x81, 0x82, 0, 0, 0, 0, b'h', b'i'])
            .await
            .unwrap();
        let n = stream.read(&mut buf).await.unwrap();
        assert_eq!(&buf[..n], &[0x81, 0x02, b'h', b'i']);

        let mut peer = TcpStream::connect(addr).await.unwrap();
        peer.write_all(b"GET /peer HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
            .await
            .unwrap();
        assert!(read_to_end(&mut peer).await.contains("127.0.0.1:"));
    }

    #[tokio::test]
    async fn shutdown_stops_listening_and_gives_up_on_a_request_that_never_ends() {
        let app = Router::new().route("/hold", get(std::future::pending::<&'static str>));
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (stop, stopped) = tokio::sync::oneshot::channel::<()>();
        let limits = Limits {
            header_timeout: Duration::from_secs(30),
            write_timeout: Duration::from_secs(60),
            max_connections: 8,
            drain_timeout: Duration::from_secs(2),
        };
        let server = tokio::spawn(serve_with_limits(
            listener.into(),
            app,
            (
                Door::shut(),
                async move {
                    let _ = stopped.await;
                },
                std::future::ready(()),
            ),
            limits,
        ));
        let mut held = TcpStream::connect(addr).await.unwrap();
        held.write_all(b"GET /hold HTTP/1.1\r\nHost: x\r\n\r\n")
            .await
            .unwrap();
        tokio::time::sleep(Duration::from_millis(200)).await;

        stop.send(()).unwrap();
        tokio::time::sleep(Duration::from_millis(300)).await;
        assert!(!server.is_finished(), "serve returned before its deadline");
        assert!(
            TcpStream::connect(addr).await.is_err(),
            "the listener stayed open while the server drained"
        );
        let ended = tokio::time::timeout(Duration::from_secs(5), server).await;
        assert!(ended.is_ok(), "serve waited on a request that never ends");
    }

    /// The caller has left, so no connection tells of the write any more.
    #[tokio::test]
    async fn shutdown_waits_for_a_write_whose_caller_is_gone() {
        let done = Arc::new(AtomicUsize::new(0));
        let written = done.clone();
        let write = move || async move {
            tokio::time::sleep(Duration::from_secs(1)).await;
            written.store(1, Ordering::SeqCst);
        };
        let app = Router::new().route("/write", axum::routing::post(write));
        let app = crate::http::finish_writes::finish_writes(app, Duration::from_secs(30));
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (stop, stopped) = tokio::sync::oneshot::channel::<()>();
        let limits = Limits {
            header_timeout: Duration::from_secs(30),
            write_timeout: Duration::from_secs(60),
            max_connections: 8,
            drain_timeout: Duration::from_secs(8),
        };
        let stopped = async move {
            let _ = stopped.await;
        };
        let server = tokio::spawn(serve_with_limits(
            listener.into(),
            app,
            (Door::shut(), stopped, std::future::ready(())),
            limits,
        ));
        let mut caller = TcpStream::connect(addr).await.unwrap();
        let post = b"POST /write HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\n\r\n";
        caller.write_all(post).await.unwrap();
        tokio::time::sleep(Duration::from_millis(200)).await;
        drop(caller);
        stop.send(()).unwrap();
        server.await.unwrap().unwrap();
        assert_eq!(done.load(Ordering::SeqCst), 1);
    }

    #[tokio::test]
    async fn a_reader_that_stops_reading_a_download_is_dropped() {
        let addr = start_with(Limits {
            header_timeout: Duration::from_secs(30),
            write_timeout: Duration::from_millis(300),
            max_connections: 8,
            drain_timeout: Duration::from_secs(5),
        })
        .await;
        let mut stalled = TcpStream::connect(addr).await.unwrap();
        stalled
            .write_all(b"GET /endless HTTP/1.1\r\nHost: x\r\n\r\n")
            .await
            .unwrap();
        tokio::time::sleep(Duration::from_secs(1)).await;
        let ended = tokio::time::timeout(Duration::from_secs(10), read_to_end(&mut stalled)).await;
        assert!(ended.is_ok(), "the stalled download was never cut off");
    }

    #[tokio::test]
    async fn a_reader_that_stops_reading_leaves_little_of_the_response_in_the_server() {
        let taken = Arc::new(AtomicUsize::new(0));
        let counter = taken.clone();
        let app = Router::new().route("/endless", get(move || async move { endless(counter) }));
        let addr = serve_app(
            app,
            Limits {
                header_timeout: Duration::from_secs(30),
                write_timeout: Duration::from_secs(60),
                max_connections: 8,
                drain_timeout: Duration::from_secs(5),
            },
        )
        .await;
        let client = TcpSocket::new_v4().unwrap();
        client.set_recv_buffer_size(16 * 1024).unwrap();
        let mut stalled = client.connect(addr).await.unwrap();
        stalled
            .write_all(b"GET /endless HTTP/1.1\r\nHost: x\r\n\r\n")
            .await
            .unwrap();
        let held = until_steady(&taken).await;
        // Bounded it is 3 chunks; hyper's default buffer makes it 7, an autotuned send buffer ~40.
        assert!(
            held <= 5 * 64 * 1024,
            "the server took {held} bytes of the response for a peer that read none"
        );
    }
}
