// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Rate limit headers that tell a library the native budget it is really held to.

use std::sync::{Arc, OnceLock};

use axum::extract::{Request, State};
use axum::http::header::CONTENT_TYPE;
use axum::http::{HeaderMap, HeaderName, HeaderValue, StatusCode};
use axum::middleware::Next;
use axum::response::Response;

use crate::discord::Discord;
use crate::http::in_process::{Meter, Payer};
use crate::store::now_ms;

const LIMIT: HeaderName = HeaderName::from_static("x-ratelimit-limit");
const REMAINING: HeaderName = HeaderName::from_static("x-ratelimit-remaining");
const RESET: HeaderName = HeaderName::from_static("x-ratelimit-reset");
const RESET_AFTER: HeaderName = HeaderName::from_static("x-ratelimit-reset-after");
const BUCKET: HeaderName = HeaderName::from_static("x-ratelimit-bucket");

/// What a request turned out to cost, and whom; set while it is answered.
#[derive(Clone, Default)]
pub(super) struct Bill {
    pub(super) meter: Arc<Meter>,
    pub(super) payer: Arc<OnceLock<Payer>>,
}

pub(super) async fn headers(
    State(discord): State<Discord>,
    mut request: Request,
    next: Next,
) -> Response {
    let bill = Bill::default();
    request.extensions_mut().insert(bill.clone());
    let mut reply = next.run(request).await;
    if let (Some(class), Some(payer)) = (bill.meter.charged(), bill.payer.get()) {
        let left = discord.app.limiter.remaining(class, &payer.key());
        let (burst, refill) = class.budget();
        put(reply.headers_mut(), &window(burst, refill, left));
        if let Ok(name) = HeaderValue::from_str(&format!("{class:?}").to_lowercase()) {
            reply.headers_mut().insert(BUCKET, name);
        }
    }
    // Discord's empty answers have a type too.
    if reply.status() == StatusCode::NO_CONTENT {
        let html = HeaderValue::from_static("text/html; charset=utf-8");
        reply.headers_mut().entry(CONTENT_TYPE).or_insert(html);
    }
    reply
}

struct Window {
    limit: u64,
    remaining: u64,
    reset_after: f64,
}

/// A steadily refilled budget as a window. An empty one is a window of a single request,
/// so that a library waits for the next token and not for the whole budget.
fn window(burst: f64, refill: f64, left: f64) -> Window {
    match left < 1.0 {
        true => Window {
            limit: 1,
            remaining: 0,
            reset_after: (1.0 - left) / refill,
        },
        false => Window {
            limit: burst as u64,
            remaining: left as u64,
            reset_after: (burst - left) / refill,
        },
    }
}

fn put(headers: &mut HeaderMap, window: &Window) {
    let reset = now_ms() as f64 / 1000.0 + window.reset_after;
    for (name, value) in [
        (LIMIT, window.limit.to_string()),
        (REMAINING, window.remaining.to_string()),
        (RESET, format!("{reset:.3}")),
        (RESET_AFTER, format!("{:.3}", window.reset_after)),
    ] {
        if let Ok(value) = HeaderValue::from_str(&value) {
            headers.insert(name, value);
        }
    }
}

/// Lets a request that already began run to its end when the library hangs up, as native writes do.
pub(super) async fn finish(request: Request, next: Next) -> Response {
    match crate::sleep::work::spawn("requests", next.run(request)).await {
        Ok(reply) => reply,
        Err(broken) => std::panic::resume_unwind(broken.into_panic()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_empty_budget_asks_for_one_tokens_wait() {
        let empty = window(30.0, 5.0, 0.5);
        assert_eq!((empty.limit, empty.remaining), (1, 0));
        assert!((empty.reset_after - 0.1).abs() < 1e-9);
        let full = window(30.0, 5.0, 29.0);
        assert_eq!((full.limit, full.remaining), (30, 29));
    }
}
