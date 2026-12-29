// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What [`PushSender`] sends about calls: a ring, how it ended, and who hears of a voice call.

use std::collections::HashSet;

use super::{PushSender, VoiceNotice, call_end, call_ring, voice_notice};
use crate::ids::{CallRingId, ChannelId, UserId};
use crate::sleep::work;
use crate::store::Store;

impl PushSender {
    /// Considers pushing a wake for a DM call ring that was just started.
    ///
    /// The same synchronous-and-cheap shape [`Self::notify_message`] already
    /// has: a disabled sender returns immediately, and everything else -
    /// the preference check, the lookup, sealing, and the relay call - runs
    /// in a detached background task so this never blocks the `ring` route's
    /// own response. No debounce: see `call_ring`'s own module doc for why a
    /// ring never needs one.
    pub fn notify_call_ring(
        &self,
        store: Store,
        channel_id: ChannelId,
        ring_id: CallRingId,
        caller_id: UserId,
        callee_id: UserId,
    ) {
        let Some(enabled) = self.ready() else {
            return;
        };
        work::spawn(
            "pushes",
            call_ring::deliver(enabled, store, channel_id, ring_id, caller_id, callee_id),
        );
    }

    /// Tells the callee's devices a ring ended, whatever ended it, so none keeps ringing.
    pub fn notify_call_end(
        &self,
        store: Store,
        channel_id: ChannelId,
        ring_id: CallRingId,
        caller_id: UserId,
    ) {
        let Some(enabled) = self.ready() else {
            return;
        };
        enabled.mark_ring_ended(ring_id);
        work::spawn(
            "pushes",
            call_end::deliver(enabled, store, channel_id, ring_id, caller_id),
        );
    }

    /// [`Self::notify_call_end`] for one callee of a ring that goes on for the others.
    pub fn notify_ring_declined(
        &self,
        store: Store,
        channel_id: ChannelId,
        ring_id: CallRingId,
        callee_id: UserId,
    ) {
        let Some(enabled) = self.ready() else {
            return;
        };
        work::spawn(
            "pushes",
            call_end::tell(enabled, store, channel_id, ring_id, vec![callee_id]),
        );
    }

    /// Wakes the devices of members who asked to hear that a voice call started, grew or went live.
    /// Returns the members the relay delivered to.
    pub async fn notify_voice_activity(
        &self,
        store: Store,
        notice: VoiceNotice,
    ) -> HashSet<UserId> {
        let Some(enabled) = self.ready() else {
            return HashSet::new();
        };
        voice_notice::deliver(enabled, &self.read_clear, store, notice).await
    }
}
