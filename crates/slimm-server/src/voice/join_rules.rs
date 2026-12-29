// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whether a call still takes one more person: a room's lock, a channel's user limit and the
//! Space's plan. Asked by the join itself, by a moderator's move and by the AFK timeout.

use super::{VoiceError, VoiceService};
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::store::{Channel, Store};

/// Why a call takes nobody else right now.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum JoinRefused {
    /// The Space's plan allows this many people in one call.
    PlanFull(u32),
    Locked,
    Full,
}

/// The room's owner, or anyone with MANAGE_CHANNELS.
pub(crate) async fn manages(
    store: &Store,
    channel: &Channel,
    user: UserId,
) -> anyhow::Result<bool> {
    if channel.room.owner_id == Some(user) {
        return Ok(true);
    }
    let held = store.base_permissions(user).await?;
    Ok(held.contains(Permissions::MANAGE_CHANNELS))
}

/// What keeps `user` out of the call on `channel`, if anything. Someone already in it can always
/// rejoin, and the room's owner and anyone with MANAGE_CHANNELS are turned away by the plan alone.
pub(crate) async fn join_refused(
    store: &Store,
    voice: &VoiceService,
    channel: &Channel,
    user: UserId,
) -> Result<Option<JoinRefused>, VoiceError> {
    let plan = voice.people_max();
    let locked = channel.room.is_room() && channel.room.locked;
    if !locked && channel.room.user_limit == 0 && plan.is_none() {
        return Ok(None);
    }
    let manages = manages(store, channel, user).await?;
    if manages && plan.is_none() {
        return Ok(None);
    }
    let present = match voice.list_participants(channel.id).await {
        Ok(list) => list,
        // Nothing to count against without an SFU, and nothing to join either.
        Err(VoiceError::Unavailable) => return Ok(None),
        Err(err) => return Err(err),
    };
    if present.iter().any(|p| p.user_id == user) {
        return Ok(None);
    }
    if let Some(most) = plan.filter(|most| present.len() >= *most as usize) {
        return Ok(Some(JoinRefused::PlanFull(most)));
    }
    if manages {
        return Ok(None);
    }
    if locked {
        return Ok(Some(JoinRefused::Locked));
    }
    let is_full = channel.room.user_limit > 0 && present.len() as i64 >= channel.room.user_limit;
    Ok(is_full.then_some(JoinRefused::Full))
}
