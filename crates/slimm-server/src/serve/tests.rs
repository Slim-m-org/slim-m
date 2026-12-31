// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Tests of the listener: header and write timeouts, the connection cap, shutdown.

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
        .write_all(
            b"POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 6\r\nConnection: close\r\n\r\nabc",
        )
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
