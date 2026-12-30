// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reads about what one principal may do: a bot's view of a member's effective permissions, so a
//! permission-gated command works without MANAGE_ROLES, and where a member is shut out of channels.

use axum::Router;
use axum::extract::{Path, State};
use axum::routing::get;
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, Query};
use super::joining::is_shown;
use super::messages::parse_uuid;
use crate::ids::{ChannelId, UserId};
use crate::permissions::names::names_of;
use crate::permissions::{Permissions, mask_unless_viewable};

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/members/{user_id}/permissions", get(get_permissions))
        .route("/me/permissions", get(get_own_permissions))
        .route(
            "/members/{user_id}/hidden-channels",
            get(get_hidden_channels),
        )
}

#[derive(Deserialize)]
struct MemberPermissionsParams {
    channel_id: Option<String>,
}

#[derive(Serialize)]
struct MemberPermissionsDto {
    user_id: String,
    /// The member's permission bitmask, deployment-wide or in `channel_id`, timeout already subtracted.
    permissions: i64,
    /// Echoes the scoping channel, so a bot can tell this server applied it.
    #[serde(skip_serializing_if = "Option::is_none")]
    channel_id: Option<String>,
}

/// Bot accounts only: a person reads their own bits from `/me`, and nothing
/// here can change a role.
async fn get_permissions(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
    Path(user_id): Path<String>,
    Query(params): Query<MemberPermissionsParams>,
) -> Result<Json<MemberPermissionsDto>, ApiError> {
    if !state.store.is_bot(ctx.user_id).await? {
        return Err(ApiError::Forbidden);
    }
    let user_id = UserId(parse_uuid(&user_id)?);
    let channel_id = params
        .channel_id
        .as_deref()
        .map(|raw| parse_uuid(raw).map(ChannelId))
        .transpose()?;
    if state.store.user_profile(user_id).await?.is_none()
        || !is_shown(&state, ctx.user_id, user_id).await?
    {
        return Err(ApiError::NotFound("no such member"));
    }
    let permissions = match channel_id {
        Some(channel_id) => in_channel(&state, ctx.user_id, user_id, channel_id).await?,
        None => state.store.base_permissions(user_id).await?,
    };
    Ok(Json(MemberPermissionsDto {
        user_id: user_id.to_string(),
        permissions: permissions.bits(),
        channel_id: channel_id.map(|id| id.to_string()),
    }))
}

/// Zero unless both the bot and the member can view the channel, so this
/// answers a hidden channel exactly like a missing one (decision 0011).
async fn in_channel(
    state: &AppState,
    bot_id: UserId,
    user_id: UserId,
    channel_id: ChannelId,
) -> Result<Permissions, ApiError> {
    let bot = state
        .store
        .permissions_in_channel(bot_id, channel_id)
        .await?;
    if !bot.contains(Permissions::VIEW_CHANNEL) {
        return Ok(Permissions::NONE);
    }
    let member = state
        .store
        .permissions_in_channel(user_id, channel_id)
        .await?;
    Ok(mask_unless_viewable(member))
}

#[derive(Serialize)]
struct OwnPermissionsDto {
    /// The caller's bitmask, timeout subtracted: deployment-wide, or in `channel_id`.
    permissions: i64,
    /// The name of every set bit, so a client needs no bit table.
    names: Vec<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    channel_id: Option<String>,
}

/// The caller's own resolved permissions by name; a channel they cannot view reads as zero.
async fn get_own_permissions(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
    Query(params): Query<MemberPermissionsParams>,
) -> Result<Json<OwnPermissionsDto>, ApiError> {
    let channel_id = params
        .channel_id
        .as_deref()
        .map(|raw| parse_uuid(raw).map(ChannelId))
        .transpose()?;
    let permissions = match channel_id {
        Some(channel_id) => mask_unless_viewable(
            state
                .store
                .permissions_in_channel(ctx.user_id, channel_id)
                .await?,
        ),
        None => state.store.base_permissions(ctx.user_id).await?,
    };
    Ok(Json(OwnPermissionsDto {
        permissions: permissions.bits(),
        names: names_of(permissions),
        channel_id: channel_id.map(|id| id.to_string()),
    }))
}

#[derive(Serialize)]
struct HiddenChannelsDto {
    channel_ids: Vec<String>,
}

/// The channels whose own overwrite on this member denies View, narrowed to the ones the caller
/// views and holds MANAGE_ROLES in, which are the ones they could give back.
async fn get_hidden_channels(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
    Path(user_id): Path<String>,
) -> Result<Json<HiddenChannelsDto>, ApiError> {
    let user_id = UserId(parse_uuid(&user_id)?);
    if !is_shown(&state, ctx.user_id, user_id).await? {
        let channel_ids = Vec::new();
        return Ok(Json(HiddenChannelsDto { channel_ids }));
    }
    let managed = Permissions::VIEW_CHANNEL.union(Permissions::MANAGE_ROLES);
    // Anybody may ask, so somebody who could be told nothing costs next to nothing.
    let hidden = match state
        .store
        .may_hold_somewhere(ctx.user_id, Permissions::MANAGE_ROLES)
        .await?
    {
        true => {
            state
                .store
                .channels_denying_member(user_id, Permissions::VIEW_CHANNEL)
                .await?
        }
        false => Vec::new(),
    };
    let mine = state
        .store
        .permissions_in_channels(ctx.user_id, &hidden)
        .await?;
    let channel_ids = hidden
        .into_iter()
        .filter(|id| mine.get(id).is_some_and(|held| held.contains(managed)))
        .map(|id| id.to_string())
        .collect();
    Ok(Json(HiddenChannelsDto { channel_ids }))
}
