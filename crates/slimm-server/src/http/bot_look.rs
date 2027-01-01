// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's picture, banner and call tile picture set by somebody who manages the bot.
//! Same checks and limits as a person's own; the last upload wins, whoever made it.

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::routing::post;

use super::AppState;
use super::bots::guard_over_bot;
use super::error::ApiError;
use super::extract::{Bytes, Json, PROFILE_EDIT, UPLOAD, require_human, require_manage_server};
use super::joining::profile_changed;
use super::messages::parse_uuid;
use super::participant::Participant;
use super::space_owner::turn_for;
use super::user_avatars::{avatar_was_cleared, fitted_avatar, not_kept, show};
use super::users::{AVATAR_MAX_BYTES, UserDto, to_dto};
use super::wide_pictures::WidePicture;
use crate::ids::UserId;
use crate::store::SessionContext;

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
        .route(
            "/bots/{bot_id}/call-tile-picture",
            post(upload_bot_call_tile_picture).delete(delete_bot_call_tile_picture),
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

const NO_BOT: ApiError = ApiError::NotFound("no such bot");

#[derive(Clone, Copy)]
enum Look {
    Avatar,
    Wide(WidePicture),
}

/// Judged once more in the turn, for reading and fitting the picture took a while. Until then
/// the bot keeps the one from before.
async fn set_look(
    state: &AppState,
    caller: &SessionContext,
    bot_id: &str,
    (look, body): (Look, &[u8]),
) -> Result<Json<UserDto>, ApiError> {
    let bot = managed_bot(state, caller.user_id, bot_id).await?;
    let picture = match look {
        Look::Avatar => fitted_avatar(body).await?,
        Look::Wide(which) => which.fitted(body).await?,
    };
    let _guard = state.media.profile_guard().await;
    let account = bot.to_string();
    let picture = match look {
        Look::Avatar => state.media.hold_avatar(&account, picture).await,
        Look::Wide(which) => which.hold(&state.media, &account, picture).await,
    };
    let picture = picture.map_err(not_kept)?;
    let (judge, mut turn) = turn_for(state, caller).await?;
    managed_bot(&judge, caller.user_id, bot_id).await?;
    let stamped = match look {
        Look::Avatar => judge.store.stamp_avatar(&mut turn, bot).await?,
        Look::Wide(which) => which.stamp(&judge.store, &mut turn, bot).await?,
    };
    if !stamped {
        return Err(NO_BOT);
    }
    show(state, turn, picture).await?;
    profile_changed(state, bot).await;
    let user = state.store.user_profile(bot).await?.ok_or(NO_BOT)?;
    Ok(Json(to_dto(&state.store, user).await?))
}

async fn clear_look(
    state: &AppState,
    caller: &SessionContext,
    bot_id: &str,
    look: Look,
) -> Result<StatusCode, ApiError> {
    managed_bot(state, caller.user_id, bot_id).await?;
    let _guard = state.media.profile_guard().await;
    let (judge, turn) = turn_for(state, caller).await?;
    let bot = managed_bot(&judge, caller.user_id, bot_id).await?;
    let before = judge.store.user_profile(bot).await?;
    match look {
        Look::Avatar => {
            let had_one = before.is_some_and(|user| user.avatar_updated_at.is_some());
            judge.store.clear_avatar_in(turn, bot).await?;
            avatar_was_cleared(state, bot, had_one).await;
        }
        Look::Wide(which) => {
            let had_one = before.is_some_and(|user| which.version_of(&user).is_some());
            which.clear_in(&judge.store, turn, bot).await?;
            which.was_cleared(state, bot, had_one).await;
        }
    }
    Ok(StatusCode::NO_CONTENT)
}

async fn upload_bot_avatar(
    Participant(ctx): Participant<UPLOAD>,
    State(state): State<AppState>,
    Path(bot_id): Path<String>,
    Bytes(body): Bytes,
) -> Result<Json<UserDto>, ApiError> {
    set_look(&state, &ctx, &bot_id, (Look::Avatar, &body)).await
}

async fn delete_bot_avatar(
    Participant(ctx): Participant<PROFILE_EDIT>,
    State(state): State<AppState>,
    Path(bot_id): Path<String>,
) -> Result<StatusCode, ApiError> {
    clear_look(&state, &ctx, &bot_id, Look::Avatar).await
}

async fn upload_bot_banner(
    Participant(ctx): Participant<UPLOAD>,
    State(state): State<AppState>,
    Path(bot_id): Path<String>,
    Bytes(body): Bytes,
) -> Result<Json<UserDto>, ApiError> {
    set_look(
        &state,
        &ctx,
        &bot_id,
        (Look::Wide(WidePicture::Banner), &body),
    )
    .await
}

async fn delete_bot_banner(
    Participant(ctx): Participant<PROFILE_EDIT>,
    State(state): State<AppState>,
    Path(bot_id): Path<String>,
) -> Result<StatusCode, ApiError> {
    clear_look(&state, &ctx, &bot_id, Look::Wide(WidePicture::Banner)).await
}

async fn upload_bot_call_tile_picture(
    Participant(ctx): Participant<UPLOAD>,
    State(state): State<AppState>,
    Path(bot_id): Path<String>,
    Bytes(body): Bytes,
) -> Result<Json<UserDto>, ApiError> {
    let look = Look::Wide(WidePicture::CallTile);
    set_look(&state, &ctx, &bot_id, (look, &body)).await
}

async fn delete_bot_call_tile_picture(
    Participant(ctx): Participant<PROFILE_EDIT>,
    State(state): State<AppState>,
    Path(bot_id): Path<String>,
) -> Result<StatusCode, ApiError> {
    clear_look(&state, &ctx, &bot_id, Look::Wide(WidePicture::CallTile)).await
}
