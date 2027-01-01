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
        crate::blocking::detached(async move {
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
mod tests;
