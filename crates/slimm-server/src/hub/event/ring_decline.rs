// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One callee's refusal of a ring that goes on for the others.

use crate::ids::{CallRingId, ChannelId, UserId};

/// Private to `user_id`, whose devices hear it as [`super::Event::CallRingEnded`] so that they
/// stop ringing.
#[derive(Debug, Clone, Copy)]
pub struct RingDecline {
    pub user_id: UserId,
    pub channel_id: ChannelId,
    pub ring_id: CallRingId,
}
