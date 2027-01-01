// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What whoever hosts this Space says about the sync with its bot. Not for any client: the caller
//! shows the word that only the host and this server can make (`crate::host_line`).

use axum::Router;
use axum::extract::{DefaultBodyLimit, FromRequestParts, State};
use axum::http::request::Parts;
use axum::routing::post;
use serde::Serialize;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{Json, LIVEKIT_WEBHOOK, RateLimited};
use crate::discord::link::Said;

const BODY_LIMIT: usize = 16 * 1024;
const HEADER: &str = "slimm-host";

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/hosted/sync", post(told))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

/// The host itself. Charged by address first, like another caller without a session.
struct Host;

impl FromRequestParts<AppState> for Host {
    type Rejection = ApiError;

    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, ApiError> {
        RateLimited::<LIVEKIT_WEBHOOK>::from_request_parts(parts, state).await?;
        let line = state.discord_links.line_of_host();
        let line = line.ok_or(ApiError::NotFound("nobody hosts this server"))?;
        let shown = parts.headers.get(HEADER);
        match line.is_the_host(shown.and_then(|it| it.to_str().ok())) {
            true => Ok(Self),
            false => Err(ApiError::Unauthorized),
        }
    }
}

#[derive(Serialize)]
struct FollowedDto {
    /// Everything that was missed is read, and what is said appears at once.
    is_live: bool,
}

/// Said again until it was answered, so twice is once.
async fn told(
    _: Host,
    State(state): State<AppState>,
    Json(said): Json<Said>,
) -> Result<Json<FollowedDto>, ApiError> {
    let is_live = state.discord_links.host_told(&state, &said).await?;
    Ok(Json(FollowedDto { is_live }))
}
