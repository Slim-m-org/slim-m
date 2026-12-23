// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who may change and who may delete a channel.

use axum::http::request::Parts;

use super::super::AppState;
use super::super::discord_rights::may_manage_thread;
use super::super::error::ApiError;
use super::super::in_process::is_inside;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::DM_CHANNEL_KIND;

/// MANAGE_CHANNELS at the deployment level, and sight of the channel itself: a
/// manager shut out of a private channel gets the 404 a missing one gets, so
/// they can neither change it nor read its name and topic back. Judged on the
/// row as it was before a delete, so a retry still succeeds. A direct message
/// is never managed here, by a party or by an administrator: it answers 404 too.
pub(in crate::http) async fn require_manager_who_sees(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
) -> Result<(), ApiError> {
    let base = state.store.base_permissions(user_id).await?;
    if !base.contains(Permissions::MANAGE_CHANNELS) {
        return Err(ApiError::Forbidden);
    }
    let missing = ApiError::NotFound("channel not found");
    let row = state.store.channel_including_deleted(channel_id).await?;
    if row.is_none_or(|channel| channel.kind == DM_CHANNEL_KIND) {
        return Err(missing);
    }
    match sees_channel(state, user_id, base, channel_id).await? {
        true => Ok(()),
        false => Err(missing),
    }
}

/// An administrator sees every other channel, one whose thread parent is gone included.
pub(super) async fn sees_channel(
    state: &AppState,
    user_id: UserId,
    base: Permissions,
    channel_id: ChannelId,
) -> Result<bool, ApiError> {
    if base.contains(Permissions::ADMINISTRATOR) {
        return Ok(true);
    }
    Ok(state
        .store
        .viewed_channel_before_delete(user_id, channel_id)
        .await?)
}

/// [`require_manager_who_sees`], but for a live thread a bot asks about through the
/// Discord-compatible API, which is for those who manage threads.
pub(super) async fn require_deleter(
    state: &AppState,
    parts: &Parts,
    user: UserId,
    id: ChannelId,
) -> Result<(), ApiError> {
    let channel = state.store.channel(id).await?;
    if !is_inside(parts) || !channel.is_some_and(|channel| channel.is_thread()) {
        return require_manager_who_sees(state, user, id).await;
    }
    let held = state.store.permissions_in_channel(user, id).await?;
    if !held.contains(Permissions::VIEW_CHANNEL) {
        return Err(ApiError::NotFound("channel not found"));
    }
    match may_manage_thread(state, parts, (user, held), id).await? {
        true => Ok(()),
        false => Err(ApiError::Forbidden),
    }
}
