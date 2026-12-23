// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's picture and banner set by somebody who manages the bot.
//! Same checks and limits as a person's own; the last upload wins, whoever made it.

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::routing::post;

use super::AppState;
use super::bots::guard_over_bot;
use super::error::ApiError;
use super::extract::{Bytes, Json, PROFILE_EDIT, UPLOAD, require_human, require_manage_server};
use super::messages::parse_uuid;
use super::participant::Participant;
use super::user_avatars::{remove_avatar, store_avatar};
use super::user_banners::{remove_banner, store_banner};
use super::users::{AVATAR_MAX_BYTES, UserDto};
use crate::ids::UserId;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route(
            "/bots/{bot_id}/avatar",
            post(upload_bot_avatar).delete(delete_bot_avatar),
        )
        .route(
            "/bots/{bot_id}/banner",
            post(upload_bot_banner).delete(delete_bot_banner),
        )
        .layer(DefaultBodyLimit::max(AVATAR_MAX_BYTES as usize))
}

/// The bot named by the path, if `caller` may change it as they may its prefix.
async fn managed_bot(state: &AppState, caller: UserId, bot_id: &str) -> Result<UserId, ApiError> {
    require_manage_server(state, caller).await?;
    require_human(state, caller).await?;
    let bot_id = UserId(parse_uuid(bot_id)?);
    guard_over_bot(state, caller, bot_id).await?;
    if state.store.is_removed(bot_id).await? {
        return Err(ApiError::Conflict(
            "restore the bot before changing its picture",
        ));
    }
    Ok(bot_id)
}

async fn upload_bot_avatar(
    Participant(ctx): Participant<UPLOAD>,
    State(state): State<AppState>,
    Path(bot_id): Path<String>,
    Bytes(body): Bytes,
) -> Result<Json<UserDto>, ApiError> {
    let bot_id = managed_bot(&state, ctx.user_id, &bot_id).await?;
    store_avatar(&state, bot_id, &body, ApiError::NotFound("no such bot")).await
}

async fn delete_bot_avatar(
    Participant(ctx): Participant<PROFILE_EDIT>,
    State(state): State<AppState>,
    Path(bot_id): Path<String>,
) -> Result<StatusCode, ApiError> {
    let bot_id = managed_bot(&state, ctx.user_id, &bot_id).await?;
    remove_avatar(&state, bot_id).await
}

async fn upload_bot_banner(
    Participant(ctx): Participant<UPLOAD>,
    State(state): State<AppState>,
    Path(bot_id): Path<String>,
    Bytes(body): Bytes,
) -> Result<Json<UserDto>, ApiError> {
    let bot_id = managed_bot(&state, ctx.user_id, &bot_id).await?;
    store_banner(&state, bot_id, &body, ApiError::NotFound("no such bot")).await
}

async fn delete_bot_banner(
    Participant(ctx): Participant<PROFILE_EDIT>,
    State(state): State<AppState>,
    Path(bot_id): Path<String>,
) -> Result<StatusCode, ApiError> {
    let bot_id = managed_bot(&state, ctx.user_id, &bot_id).await?;
    remove_banner(&state, bot_id).await
}
