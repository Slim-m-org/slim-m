// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What somebody may do in a call, with the Connect that a bot's move lent them.

use super::super::AppState;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;

/// The rights of `user` in `channel` for coming in: a lent Connect counts until it is used.
pub(super) async fn to_enter(
    state: &AppState,
    user: UserId,
    channel: ChannelId,
) -> anyhow::Result<Permissions> {
    let is_lent = state.voice.move_permits().may_enter(user, channel);
    with_lent(state, (user, channel), is_lent).await
}

/// The same for being there.
pub(super) async fn to_stay(
    state: &AppState,
    user: UserId,
    channel: ChannelId,
) -> anyhow::Result<Permissions> {
    let is_lent = state.voice.move_permits().may_stay(user, channel);
    with_lent(state, (user, channel), is_lent).await
}

/// Only Connect is ever lent: who may not see the channel, or is timed out, gets nothing.
async fn with_lent(
    state: &AppState,
    (user, channel): (UserId, ChannelId),
    is_lent: bool,
) -> anyhow::Result<Permissions> {
    let held = state.store.permissions_in_channel(user, channel).await?;
    if is_lent && may_be_lent(state, user, held).await? {
        return Ok(held.union(Permissions::CONNECT));
    }
    Ok(held)
}

/// Whether Connect is all that somebody with these rights lacks.
pub(super) async fn may_be_lent(
    state: &AppState,
    user: UserId,
    held: Permissions,
) -> anyhow::Result<bool> {
    Ok(held.contains(Permissions::VIEW_CHANNEL)
        && !held.contains(Permissions::CONNECT)
        && state.store.timed_out_until(user).await?.is_none())
}
