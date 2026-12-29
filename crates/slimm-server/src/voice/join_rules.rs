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

/// What a call asks of one more person, before anybody counts who is in it.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Terms {
    plan: Option<u32>,
    /// 0 for no limit.
    user_limit: i64,
    is_locked: bool,
}

impl Terms {
    /// The terms for `user`, or `None` when nothing keeps them out. The room's owner and anyone
    /// with MANAGE_CHANNELS are held to the plan alone.
    pub(crate) async fn of(
        store: &Store,
        voice: &VoiceService,
        channel: &Channel,
        user: UserId,
    ) -> anyhow::Result<Option<Self>> {
        let mut terms = Self {
            plan: voice.people_max(),
            user_limit: channel.room.user_limit,
            is_locked: channel.room.is_room() && channel.room.locked,
        };
        if terms.is_open() {
            return Ok(None);
        }
        if manages(store, channel, user).await? {
            terms.user_limit = 0;
            terms.is_locked = false;
        }
        Ok((!terms.is_open()).then_some(terms))
    }

    fn is_open(&self) -> bool {
        self.plan.is_none() && self.user_limit == 0 && !self.is_locked
    }

    /// What keeps `user` out with `present` in the call. Someone already in it can always rejoin.
    pub(crate) fn refuse(&self, user: UserId, present: &[UserId]) -> Option<JoinRefused> {
        if present.contains(&user) {
            return None;
        }
        if let Some(most) = self.plan.filter(|most| present.len() >= *most as usize) {
            return Some(JoinRefused::PlanFull(most));
        }
        if self.is_locked {
            return Some(JoinRefused::Locked);
        }
        let is_full = self.user_limit > 0 && present.len() as i64 >= self.user_limit;
        is_full.then_some(JoinRefused::Full)
    }
}

/// What keeps `user` out of the call on `channel` right now, if anything.
pub(crate) async fn join_refused(
    store: &Store,
    voice: &VoiceService,
    channel: &Channel,
    user: UserId,
) -> Result<Option<JoinRefused>, VoiceError> {
    let Some(terms) = Terms::of(store, voice, channel, user).await? else {
        return Ok(None);
    };
    match voice.list_participants(channel.id).await {
        Ok(list) => {
            let present: Vec<UserId> = list.iter().map(|p| p.user_id).collect();
            Ok(terms.refuse(user, &present))
        }
        // Nothing to count against without an SFU, and nothing to join either.
        Err(VoiceError::Unavailable) => Ok(None),
        Err(err) => Err(err),
    }
}
