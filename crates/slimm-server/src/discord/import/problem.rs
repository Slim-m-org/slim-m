// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Why a copy waits or has ended: a word the app has its own sentence for, and one in English
//! for whoever reads the answer itself.

use slimm_discord_reader::{End, ReadError};

pub(super) const OWNER_STOPPED: &str = "owner_stopped";
pub(super) const TOKEN_REFUSED: &str = "token_refused";
pub(super) const SERVER_PROBLEM: &str = "server_problem";
pub(super) const DISK_FULL: &str = "disk_full";
pub(super) const DISCORD_AWAY: &str = "discord_away";
pub(super) const EMPTIED: &str = "emptied";
pub(super) const EXPIRED: &str = "expired";

#[derive(Debug, Clone)]
pub(in crate::discord) struct Problem {
    code: &'static str,
    words: String,
}

impl Problem {
    pub fn new(code: &'static str, words: impl Into<String>) -> Self {
        let words = words.into();
        Self { code, words }
    }

    /// As it is kept: the code and the words.
    pub fn kept(&self) -> (&str, &str) {
        (self.code, &self.words)
    }
}

impl From<End> for Problem {
    fn from(end: End) -> Self {
        let code = match end {
            End::Stopped => OWNER_STOPPED,
            End::BotRemoved => "bot_removed",
            End::OwnerChanged => "owner_changed",
        };
        Self::new(code, end.to_string())
    }
}

impl From<ReadError> for Problem {
    fn from(err: ReadError) -> Self {
        let code = match err {
            ReadError::Ended(end) => return end.into(),
            ReadError::Token => TOKEN_REFUSED,
            ReadError::NoContent => "no_message_content",
            _ => DISCORD_AWAY,
        };
        Self::new(code, err.to_string())
    }
}
