// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the voice service knows from heartbeats: who is in which call, and who said goodbye.

use super::{IN_CALL_WITHIN, VoiceService, heartbeat};
use crate::ids::{ChannelId, UserId};

impl VoiceService {
    /// Records that `user_id` is still on `channel_id`'s call as of now,
    /// reporting whether this was the first heartbeat recorded for this
    /// `(user, channel)` pair - a real join rather than a routine refresh.
    /// `http::voice`'s handler uses this rather than a separate
    /// [`Self::has_heartbeat`] check followed by a plain record: two
    /// concurrent first heartbeats for the same pair could otherwise both
    /// observe "not present yet" across the gap between those two calls and
    /// both publish [`crate::hub::Event::VoiceActivityChanged`]. See
    /// [`heartbeat::CallHeartbeats`] for what refreshing this staves off.
    pub fn record_heartbeat_reporting_new(&self, user_id: UserId, channel_id: ChannelId) -> bool {
        self.raised_hands.seen(channel_id, user_id);
        self.heartbeats.record_reporting_new(user_id, channel_id)
    }

    /// Drops `user_id`'s heartbeat entry for `channel_id` outright,
    /// reporting whether there really was something to forget - the same
    /// single lock-held check-and-remove [`Self::record_heartbeat_reporting_new`]
    /// uses for a join, so two concurrent clean hangups for the same pair
    /// cannot both observe "still present" and both publish.
    ///
    /// Called when a client reports leaving a call cleanly: it has already
    /// disconnected from the SFU on its own, so there is nothing left for the
    /// sweep to usefully evict, only a wasted [`Self::remove_participant`]
    /// call and a misleading "removed a voice participant with no recent
    /// heartbeat" log line waiting to happen forty seconds later.
    pub fn forget_heartbeat_reporting_removed(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
    ) -> bool {
        let removed = self.say_goodbye(user_id, channel_id);
        self.take_back_card(channel_id, user_id);
        removed
    }

    /// [`Self::forget_heartbeat_reporting_removed`] for somebody who leaves by themselves. Their
    /// token stays good: a late goodbye may come after the one they or their other device took since.
    pub fn say_goodbye(&self, user_id: UserId, channel_id: ChannelId) -> bool {
        self.move_permits.end(user_id, channel_id);
        self.raised_hands.lower(channel_id, user_id);
        let removed = self
            .heartbeats
            .forget_reporting_removed(user_id, channel_id);
        self.give_up_card(channel_id, user_id);
        removed
    }

    /// Whether a heartbeat is on record for this `(user, channel)`. A test's
    /// tool for confirming a handler actually reached
    /// [`Self::record_heartbeat_reporting_new`] after the fact; a live
    /// caller deciding whether to publish a signal wants
    /// [`Self::record_heartbeat_reporting_new`] or
    /// [`Self::forget_heartbeat_reporting_removed`] instead, which answer
    /// the same question without the race a separate read-then-write opens.
    pub fn has_heartbeat(&self, user_id: UserId, channel_id: ChannelId) -> bool {
        self.heartbeats.contains(user_id, channel_id)
    }

    /// Who is beating on which call right now, from memory and without asking the SFU.
    pub fn beating(&self) -> Vec<(UserId, ChannelId)> {
        self.heartbeats
            .fresh_at(heartbeat::STALE_AFTER, std::time::Instant::now())
    }

    /// Every `(user, channel)` call with a heartbeat on record, for re-checking who may stay.
    pub fn calls(&self) -> Vec<(UserId, ChannelId)> {
        self.heartbeats.sessions()
    }

    /// Who is in `channel_id`'s call as of `now`, for deciding who to ring: a recent
    /// heartbeat, and no leave from the SFU since, so a dropped device is not counted.
    pub fn in_call_at(&self, channel_id: ChannelId, now: std::time::Instant) -> Vec<UserId> {
        self.heartbeats
            .fresh_in_at(channel_id, IN_CALL_WITHIN, now)
            .into_iter()
            .filter(|user| !self.live_state.has_left(channel_id, *user))
            .collect()
    }

    /// Whether `channel_id`'s call still has someone on it: a heartbeat not yet given up on, however
    /// late, and no leave from the SFU since.
    pub fn anyone_on_call(&self, channel_id: ChannelId) -> bool {
        self.heartbeats
            .sessions()
            .into_iter()
            .any(|(user, channel)| {
                channel == channel_id && !self.live_state.has_left(channel, user)
            })
    }

    /// [`Self::record_heartbeat_reporting_new`] with an explicit clock, so a test can put a
    /// heartbeat moments from staleness without a real sleep.
    pub fn record_heartbeat_at_for_test(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
        now: std::time::Instant,
    ) {
        self.heartbeats.record_at(user_id, channel_id, now);
    }
}
