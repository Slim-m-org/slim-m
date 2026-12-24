// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `SLIMM_READ_ONLY`: everything can be read, and nothing else changes.
//!
//! A request passes if it only reads, or if it is on [`ALLOWED`]: signing in and out, and taking
//! one's own data away or having it deleted. A new writing route is therefore refused until somebody adds it here.
//! The bot API has no list at all, and the socket has [`ALLOWED_FRAMES`].

use axum::Json;
use axum::extract::{MatchedPath, Request, State};
use axum::http::{Method, StatusCode};
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use serde::Deserialize;
use serde_json::json;

use super::error::ApiError;
use crate::hub::Hub;

/// The machine-readable reason every refused change carries.
pub(crate) const CODE: &str = "read_only";
const MESSAGE: &str = "this Space is read only for now";
/// Discord's "Missing Permissions", which bot libraries already understand.
const DISCORD_CODE: u32 = 50_013;

const ALLOWED: [(Method, &str); 13] = [
    (Method::POST, "/identity/proof"),
    (Method::POST, "/auth/login"),
    (Method::POST, "/auth/totp/verify"),
    (Method::POST, "/auth/refresh"),
    (Method::POST, "/auth/ws-ticket"),
    (Method::POST, "/auth/logout"),
    (Method::DELETE, "/devices/{device_id}"),
    (Method::DELETE, "/push"),
    (Method::DELETE, "/account"),
    (Method::POST, "/sync"),
    (Method::POST, "/exports/member"),
    (Method::POST, "/exports/space"),
    (Method::POST, "/downloads/links"),
];

/// Frames that only say what a connection wants to hear, or that it is still there.
const ALLOWED_FRAMES: [&str; 5] = ["hello", "ping", "active", "viewing", "canvas.watch"];

fn only_reads(method: &Method) -> bool {
    matches!(*method, Method::GET | Method::HEAD | Method::OPTIONS)
}

pub(crate) async fn gate(State(hub): State<Hub>, request: Request, next: Next) -> Response {
    let method = request.method();
    if !hub.is_read_only() || only_reads(method) {
        return next.run(request).await;
    }
    let path = request.extensions().get::<MatchedPath>();
    let listed = path.is_some_and(|path| {
        ALLOWED
            .iter()
            .any(|(allowed, at)| allowed == method && *at == path.as_str())
    });
    if listed {
        return next.run(request).await;
    }
    ApiError::Coded {
        status: StatusCode::FORBIDDEN,
        message: MESSAGE,
        code: CODE,
    }
    .into_response()
}

/// [`gate`] for the routes written for Discord's bot libraries, refused in their shape.
pub(crate) async fn gate_discord(State(hub): State<Hub>, request: Request, next: Next) -> Response {
    if !hub.is_read_only() || only_reads(request.method()) {
        return next.run(request).await;
    }
    let body = json!({ "code": DISCORD_CODE, "message": MESSAGE, "reason": CODE });
    (StatusCode::FORBIDDEN, Json(body)).into_response()
}

#[derive(Deserialize)]
struct Frame<'a> {
    #[serde(rename = "type", borrow)]
    kind: std::borrow::Cow<'a, str>,
}

/// Whether a socket frame may still be acted on while the Space is read only.
pub(crate) fn allows_frame(text: &str) -> bool {
    serde_json::from_str::<Frame>(text).is_ok_and(|frame| ALLOWED_FRAMES.contains(&&*frame.kind))
}
