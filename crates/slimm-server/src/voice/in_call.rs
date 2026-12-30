// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who is on a channel's call: LiveKit's webhook roster when it can be trusted, the SFU otherwise.

use std::time::Instant;

use crate::ids::{ChannelId, UserId};

use super::{Mode, RunningCall, VoiceService};

/// How a caller that has to ask the SFU wants it asked.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Listing {
    /// A fresh round trip, for callers that act on who is present.
    Fresh,
    /// [`VoiceService::list_participants_shared`], for callers that only address who is present.
    Shared,
}

impl VoiceService {
    /// What the call running in `channel_id` is. `None` with nobody in it, and always while
    /// encrypted calls are switched off.
    pub fn running_call(&self, channel_id: ChannelId) -> Option<RunningCall> {
        let is_live = self.has_anyone(channel_id);
        self.encrypted_calls
            .running(channel_id, is_live, Instant::now())
    }

    /// Whether the running call is one the server cannot hear.
    pub fn is_encrypted_call(&self, channel_id: ChannelId) -> bool {
        self.running_call(channel_id)
            .is_some_and(|call| call.is_encrypted())
    }

    /// Whether `user_id`'s app in the call on `channel_id` is known to be able to encrypt.
    pub fn is_known_to_encrypt(&self, user_id: UserId, channel_id: ChannelId) -> bool {
        self.is_encrypted_call(channel_id) || self.asked_calls.can_encrypt(user_id, channel_id)
    }

    /// The running call, or one that begins now as `mode`; the flag says whether it began.
    pub fn begin_call(&self, channel_id: ChannelId, mode: Mode) -> (RunningCall, bool) {
        let is_live = self.has_anyone(channel_id);
        let begun = self
            .encrypted_calls
            .begin(channel_id, mode, is_live, Instant::now());
        self.call_work.ring();
        begun
    }

    /// Ends `user_id`'s part in an encrypted call, once their heartbeat is forgotten. The token
    /// they came with gets them no new card either.
    pub fn take_back_card(&self, channel_id: ChannelId, user_id: UserId) {
        self.asked_calls.use_up(user_id, channel_id);
        self.give_up_card(channel_id, user_id);
    }

    /// [`Self::take_back_card`] for somebody who left or fell silent: nobody put them out, so a
    /// heartbeat brings them back.
    pub fn give_up_card(&self, channel_id: ChannelId, user_id: UserId) {
        let somebody_else = self.anyone_on_call(channel_id)
            || self
                .live_state
                .present(channel_id)
                .iter()
                .any(|present| *present != user_id);
        self.encrypted_calls
            .leave(channel_id, user_id, !somebody_else);
    }

    /// One pass over the running calls; hands back the ones that are over.
    pub fn tidy_running_calls(&self, now: Instant) -> Vec<RunningCall> {
        self.encrypted_calls.tidy(
            now,
            |user, channel| {
                self.has_heartbeat(user, channel) || self.live_state.is_present(channel, user)
            },
            |channel| self.has_anyone(channel),
        )
    }

    /// Anyone at all, by heartbeat or by the SFU's word.
    fn has_anyone(&self, channel_id: ChannelId) -> bool {
        self.anyone_on_call(channel_id) || !self.live_state.present(channel_id).is_empty()
    }

    /// The webhook roster when it can be trusted: someone is known and the channel was read off
    /// the SFU since a restart. `None` means only the SFU can say.
    pub fn trusted_roster(&self, channel_id: ChannelId) -> Option<Vec<UserId>> {
        let live = self.live_state();
        let present = live.present(channel_id);
        (!present.is_empty() && live.is_reconciled(channel_id)).then_some(present)
    }

    /// [`Self::trusted_roster`], else the SFU's own list, else the untrusted roster when the SFU
    /// cannot be reached.
    pub async fn in_call(&self, channel_id: ChannelId, listing: Listing) -> Vec<UserId> {
        if let Some(present) = self.trusted_roster(channel_id) {
            return present;
        }
        let listed = match listing {
            Listing::Fresh => self.list_participants(channel_id).await,
            Listing::Shared => self.list_participants_shared(channel_id).await,
        };
        match listed {
            Ok(listed) => listed.into_iter().map(|p| p.user_id).collect(),
            Err(_) => self.live_state().present(channel_id),
        }
    }
}
