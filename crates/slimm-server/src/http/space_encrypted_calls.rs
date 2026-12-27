// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET`/`PATCH /space/encrypted-calls`: whether this Space allows end-to-end encrypted calls
//! (decision 0171). A change is true for the next call and touches no running one.

use axum::Router;
use axum::extract::{DefaultBodyLimit, State};
use axum::http::request::Parts;
use axum::routing::get;
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::extract::{Authed, AuthedLimited, Json, WRITE, enforce, require_manage_server};
use crate::config::EncryptedCalls;
use crate::hub::Event;
use crate::ratelimit::Class;

const BODY_LIMIT: usize = 256;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/space/encrypted-calls", get(read).patch(update))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Serialize)]
struct EncryptedCallsDto {
    allowed: bool,
    /// How far the operator has switched them on: `off`, `direct` or `all`.
    available: &'static str,
}

#[derive(Deserialize)]
struct UpdateRequest {
    allowed: bool,
}

async fn read(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
) -> Result<Json<EncryptedCallsDto>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    require_manage_server(&state, ctx.user_id).await?;
    Ok(Json(EncryptedCallsDto {
        allowed: state.store.encrypted_calls_allowed().await?,
        available: state.voice.encrypted_calls().level().as_str(),
    }))
}

async fn update(
    State(state): State<AppState>,
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Json(body): Json<UpdateRequest>,
) -> Result<Json<EncryptedCallsDto>, ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    let level = state.voice.encrypted_calls().level();
    if level == EncryptedCalls::Off {
        return Err(ApiError::NotConfigured(
            "this server has no encrypted calls",
        ));
    }
    state
        .store
        .set_encrypted_calls_allowed(body.allowed)
        .await?;
    state.hub.publish(Event::SpaceSettingsChanged);
    Ok(Json(EncryptedCallsDto {
        allowed: body.allowed,
        available: level.as_str(),
    }))
}
