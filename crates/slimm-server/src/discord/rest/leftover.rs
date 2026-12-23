// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What is still on its way when a call is answered. A refusal often comes before the file was
//! read, and a connection that closes under an upload hides the reason: discord.py sees only
//! that it could not send.

use std::sync::{Arc, Mutex, PoisonError};
use std::task::{Context, Poll};
use std::time::Duration;

use axum::body::{Body, BodyDataStream, Bytes, HttpBody};
use axum::extract::Request;
use axum::middleware::Next;
use axum::response::Response;
use futures_util::StreamExt;
use futures_util::stream::poll_fn;

/// More than an emoji or a sound. Past either, the connection closes as before.
const MOST: usize = 1024 * 1024;
const PATIENCE: Duration = Duration::from_secs(5);

#[derive(Clone)]
struct Shared(Arc<Mutex<BodyDataStream>>);

impl Shared {
    fn poll(&self, cx: &mut Context<'_>) -> Poll<Option<Result<Bytes, axum::Error>>> {
        let mut body = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        body.poll_next_unpin(cx)
    }

    async fn read_out(self) {
        let mut left = MOST;
        let mut parts = poll_fn(|cx| self.poll(cx));
        while let Some(Ok(part)) = parts.next().await {
            let Some(less) = left.checked_sub(part.len()) else {
                return;
            };
            left = less;
        }
    }
}

/// Holds the answer back until the caller has sent the rest of a small call.
pub(super) async fn read_out(request: Request, next: Next) -> Response {
    if request.body().is_end_stream() {
        return next.run(request).await;
    }
    let (head, body) = request.into_parts();
    let shared = Shared(Arc::new(Mutex::new(body.into_data_stream())));
    let lent = shared.clone();
    let body = Body::from_stream(poll_fn(move |cx| lent.poll(cx)));
    let reply = next.run(Request::from_parts(head, body)).await;
    let _ = tokio::time::timeout(PATIENCE, shared.read_out()).await;
    reply
}
