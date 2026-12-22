// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The payload of [`super::Event::VoiceCommandConfirm`]: who a spoken "kick" or "timeout" could mean.

use crate::ids::{ChannelId, UserId};

/// What the speaker asked for. Open-ended on the wire, so a client drops one it does not know.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SpokenAct {
    Eject,
    TimeOut { seconds: u32 },
}

/// One person the heard name could mean.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SpokenCandidate {
    pub user_id: UserId,
    pub display_name: String,
    pub username: String,
    /// The matching name they had when it was said, if it has changed since.
    pub was: Option<String>,
}

/// An offer to the speaker. It changes nothing and grants nothing.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SpokenConfirm {
    /// The account that spoke; the only one that receives it.
    pub speaker: UserId,
    pub channel_id: ChannelId,
    pub act: SpokenAct,
    pub heard: String,
    pub candidates: Vec<SpokenCandidate>,
    pub more: bool,
}
