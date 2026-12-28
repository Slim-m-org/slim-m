// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A space-local display name (decisions 0055 and 0144).
//!
//! Naming another member or bot is gated on KICK_MEMBERS and the same
//! no-escalation rule as a timeout, since it is the same tier of act. Naming
//! yourself, by `/me/nickname` or your own id, needs only CHANGE_NICKNAME and
//! is not a moderation act. The account's own `display_name` is never
//! written, so a clear restores it.

use crate::http::space_owner::turn_for;
use crate::store::SessionContext;
use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::routing::put;
use serde::Deserialize;

use super::super::AppState;
use super::super::auth::validate_label;
use super::super::error::ApiError;
use super::super::extract::{Authed, AuthedLimited, Json, WRITE, enforce};
use super::super::messages::parse_uuid;
use super::super::new_account::{self, Act};
use super::super::participant::{Participant, require_participant};
use super::{authorize, require};
use crate::hub::Event;
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::ratelimit::Class;

const BODY_LIMIT: usize = 4 * 1024;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route(
            "/members/{user_id}/nickname",
            put(set_nickname).delete(clear_nickname),
        )
        .route(
            "/me/nickname",
            put(set_my_nickname).delete(clear_my_nickname),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Deserialize)]
struct NicknameRequest {
    nickname: String,
}

/// The right a nickname change takes, whoever the target is ranked against.
async fn require_nickname_right(
    state: &AppState,
    caller: UserId,
    target: UserId,
) -> Result<(), ApiError> {
    let needed = if caller == target {
        Permissions::CHANGE_NICKNAME
    } else {
        Permissions::KICK_MEMBERS
    };
    require(state, caller, needed).await
}

/// Who may act: yourself with CHANGE_NICKNAME, anyone else with KICK_MEMBERS.
async fn authorize_nickname(
    state: &AppState,
    caller: UserId,
    target: UserId,
) -> Result<(), ApiError> {
    if caller == target {
        return require(state, caller, Permissions::CHANGE_NICKNAME).await;
    }
    authorize(state, caller, target, Permissions::KICK_MEMBERS).await
}

async fn apply_set(
    state: &AppState,
    ctx: &SessionContext,
    target: UserId,
    raw: &str,
) -> Result<StatusCode, ApiError> {
    let caller = ctx.user_id;
    require_nickname_right(state, caller, target).await?;
    new_account::ask(state, caller, Act::Show(&[raw])).await?;
    let (judging, turn) = turn_for(state, ctx).await?;
    authorize_nickname(&judging, caller, target).await?;
    let nickname = raw.trim();
    validate_label(nickname, "nickname must be 1 to 64 characters")?;
    match state
        .store
        .set_nickname_in(turn, target, nickname, caller)
        .await?
    {
        None => return Err(ApiError::NotFound("no such member")),
        Some(true) => state.hub.publish(Event::ProfileChanged(target)),
        Some(false) => {}
    }
    Ok(StatusCode::NO_CONTENT)
}

async fn apply_clear(
    state: &AppState,
    ctx: &SessionContext,
    target: UserId,
) -> Result<StatusCode, ApiError> {
    let caller = ctx.user_id;
    require_nickname_right(state, caller, target).await?;
    let (judging, turn) = turn_for(state, ctx).await?;
    authorize_nickname(&judging, caller, target).await?;
    if state.store.clear_nickname_in(turn, target, caller).await? {
        state.hub.publish(Event::ProfileChanged(target));
    }
    Ok(StatusCode::NO_CONTENT)
}

/// Sets the nickname, replacing any already on this member. Requires
/// KICK_MEMBERS, or CHANGE_NICKNAME for your own id.
async fn set_nickname(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<NicknameRequest>,
) -> Result<StatusCode, ApiError> {
    let target = UserId(parse_uuid(&user_id)?);
    if target == ctx.user_id {
        require_participant(&state, ctx.user_id).await?;
    }
    apply_set(&state, &ctx, target, &req.nickname).await
}

/// Clears the nickname. Same rule as [`set_nickname`]. Idempotent.
async fn clear_nickname(
    Authed(ctx): Authed,
    parts: Parts,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let target = UserId(parse_uuid(&user_id)?);
    if target == ctx.user_id {
        require_participant(&state, ctx.user_id).await?;
    }
    apply_clear(&state, &ctx, target).await
}

/// Sets your own nickname. Requires CHANGE_NICKNAME.
async fn set_my_nickname(
    Participant(ctx): Participant<WRITE>,
    State(state): State<AppState>,
    Json(req): Json<NicknameRequest>,
) -> Result<StatusCode, ApiError> {
    apply_set(&state, &ctx, ctx.user_id, &req.nickname).await
}

/// Clears your own nickname. Requires CHANGE_NICKNAME. Idempotent.
async fn clear_my_nickname(
    Authed(ctx): Authed,
    parts: Parts,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    require_participant(&state, ctx.user_id).await?;
    apply_clear(&state, &ctx, ctx.user_id).await
}
