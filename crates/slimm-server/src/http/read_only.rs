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
use crate::state::AppState;
use crate::store::TotpPolicy;

/// The machine-readable reason every refused change carries.
pub(crate) const CODE: &str = "read_only";
const MESSAGE: &str = "this Space is read only for now";
/// Discord's "Missing Permissions", which bot libraries already understand.
const DISCORD_CODE: u32 = 50_013;

const ALLOWED: [(Method, &str); 17] = [
    (Method::POST, "/identity/proof"),
    (Method::POST, "/auth/login"),
    (Method::POST, "/auth/totp/verify"),
    (Method::POST, "/auth/refresh"),
    (Method::POST, "/auth/ws-ticket"),
    (Method::POST, "/auth/reset"),
    (Method::POST, "/admin/users/{user_id}/reset-code"),
    (Method::POST, "/auth/logout"),
    (Method::DELETE, "/devices/{device_id}"),
    (Method::DELETE, "/push"),
    (Method::DELETE, "/account"),
    (Method::POST, "/sync"),
    (Method::POST, "/me/space-list/open"),
    (Method::POST, "/exports/member"),
    (Method::POST, "/exports/space"),
    (Method::POST, "/downloads/links"),
    // Where a Space that closes is kept after all.
    (Method::POST, "/host/page"),
];

/// Setting up a second factor, open only while the Space demands one: without it an
/// administrator under that policy could not issue a reset code or export the Space.
const ALLOWED_WHEN_FACTOR_DEMANDED: [(Method, &str); 2] = [
    (Method::POST, "/auth/totp/enrol"),
    (Method::POST, "/auth/totp/confirm"),
];

/// Frames that only say what a connection wants to hear, or that it is still there.
const ALLOWED_FRAMES: [&str; 5] = ["hello", "ping", "active", "viewing", "canvas.watch"];

fn only_reads(method: &Method) -> bool {
    matches!(*method, Method::GET | Method::HEAD | Method::OPTIONS)
}

pub(crate) async fn gate(State(state): State<AppState>, request: Request, next: Next) -> Response {
    let method = request.method();
    if !state.hub.is_read_only() || only_reads(method) {
        return next.run(request).await;
    }
    let path = request.extensions().get::<MatchedPath>();
    // The front page only reads; any other method on it is the 404 of an unknown address.
    if path.is_some_and(|path| path.as_str() == "/") {
        return next.run(request).await;
    }
    let listed = |list: &[(Method, &str)]| {
        path.is_some_and(|path| {
            list.iter()
                .any(|(allowed, at)| allowed == method && *at == path.as_str())
        })
    };
    if listed(&ALLOWED) || (listed(&ALLOWED_WHEN_FACTOR_DEMANDED) && demands_a_factor(&state).await)
    {
        return next.run(request).await;
    }
    ApiError::Coded {
        status: StatusCode::FORBIDDEN,
        message: MESSAGE,
        code: CODE,
    }
    .into_response()
}

async fn demands_a_factor(state: &AppState) -> bool {
    match state.store.totp_policy().await {
        Ok(policy) => policy == TotpPolicy::RequiredForElevated,
        Err(error) => {
            tracing::warn!(%error, "could not read the two-factor policy");
            false
        }
    }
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
