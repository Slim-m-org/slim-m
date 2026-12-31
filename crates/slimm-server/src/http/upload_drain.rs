// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reads what is left of a request body after the server answered early, so a proxy sees the answer.
//!
//! hyper closes a connection whose body is unread, the kernel resets the bytes still arriving, and
//! a proxy still writing them reports 502 in place of the 429 or 404. See "Uploads over slow
//! links" in `docs/internals.md`.

use std::pin::Pin;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::task::{Context, Poll};
use std::time::Duration;

use axum::body::{Body, BodyDataStream, Bytes};
use axum::extract::Request;
use axum::http::{HeaderMap, header};
use axum::middleware::Next;
use axum::response::Response;
use futures_util::{Stream, StreamExt};

/// The most of an unread body read after an early answer; a larger one is left to close as before.
const DRAIN_MAX_BYTES: u64 = 16 * 1024 * 1024;

/// How long one drain may run, so a sender that stalls cannot hold it.
const DRAIN_MAX_TIME: Duration = Duration::from_secs(10);

/// How many drains may run at once; past it an early answer closes as before.
const MAX_DRAINS: usize = 64;

static DRAINING: AtomicUsize = AtomicUsize::new(0);

/// Middleware: hands the route a body it can read as usual, and drains whatever it left unread.
pub(super) async fn drain_unread_body(request: Request, next: Next) -> Response {
    let (parts, body) = request.into_parts();
    let declared = content_length(&parts.headers);
    let unread = Arc::new(Mutex::new(Some(body.into_data_stream())));
    let tracked = Body::from_stream(Tracked {
        unread: unread.clone(),
        has_ended: false,
    });
    let response = next.run(Request::from_parts(parts, tracked)).await;
    let rest = unread.lock().unwrap_or_else(PoisonError::into_inner).take();
    if let Some(rest) = rest
        && declared.is_none_or(|length| length <= DRAIN_MAX_BYTES)
    {
        spawn_drain(rest);
    }
    response
}

/// The body as the route reads it; the slot empties once it ends or fails, so only an unread
/// remainder is left behind in it.
struct Tracked {
    unread: Arc<Mutex<Option<BodyDataStream>>>,
    has_ended: bool,
}

impl Stream for Tracked {
    type Item = Result<Bytes, axum::Error>;

    fn poll_next(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Option<Self::Item>> {
        if self.has_ended {
            return Poll::Ready(None);
        }
        let mut slot = self.unread.lock().unwrap_or_else(PoisonError::into_inner);
        let Some(stream) = slot.as_mut() else {
            // The drain has the rest, which must not look like the end to whoever still reads.
            let taken = std::io::Error::from(std::io::ErrorKind::ConnectionAborted);
            return Poll::Ready(Some(Err(axum::Error::new(taken))));
        };
        let polled = stream.poll_next_unpin(cx);
        let has_ended = matches!(polled, Poll::Ready(None | Some(Err(_))));
        if has_ended {
            *slot = None;
        }
        drop(slot);
        self.has_ended = has_ended;
        polled
    }
}

/// One running drain, counted until dropped.
struct Draining;

impl Draining {
    fn start() -> Option<Self> {
        let running = DRAINING.fetch_add(1, Ordering::SeqCst);
        if running >= MAX_DRAINS {
            DRAINING.fetch_sub(1, Ordering::SeqCst);
            return None;
        }
        Some(Self)
    }
}

impl Drop for Draining {
    fn drop(&mut self) {
        DRAINING.fetch_sub(1, Ordering::SeqCst);
    }
}

fn spawn_drain(rest: BodyDataStream) {
    let Some(slot) = Draining::start() else {
        return;
    };
    crate::blocking::detached(async move {
        let _slot = slot;
        let _ = tokio::time::timeout(DRAIN_MAX_TIME, discard(rest)).await;
    });
}

async fn discard(mut rest: BodyDataStream) {
    let mut read: u64 = 0;
    while let Some(Ok(chunk)) = rest.next().await {
        read += chunk.len() as u64;
        if read > DRAIN_MAX_BYTES {
            return;
        }
    }
}

fn content_length(headers: &HeaderMap) -> Option<u64> {
    headers
        .get(header::CONTENT_LENGTH)?
        .to_str()
        .ok()?
        .parse()
        .ok()
}
