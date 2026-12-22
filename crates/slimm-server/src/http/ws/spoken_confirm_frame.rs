// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The `voice.command_confirm` frame: the people a spoken "kick" or "timeout" could mean,
//! private to the account that spoke.

use serde::Serialize;

use crate::hub::{SpokenAct, SpokenCandidate, SpokenConfirm};

#[derive(Serialize)]
pub(super) struct ConfirmFrame {
    channel_id: String,
    action: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    duration_seconds: Option<u32>,
    heard: String,
    candidates: Vec<CandidateDto>,
    more: bool,
}

#[derive(Serialize)]
struct CandidateDto {
    user_id: String,
    display_name: String,
    username: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    was: Option<String>,
}

impl ConfirmFrame {
    pub(super) fn new(confirm: &SpokenConfirm) -> Self {
        let (action, duration_seconds) = match confirm.act {
            SpokenAct::Eject => ("eject", None),
            SpokenAct::TimeOut { seconds } => ("time_out", Some(seconds)),
        };
        Self {
            channel_id: confirm.channel_id.to_string(),
            action,
            duration_seconds,
            heard: confirm.heard.clone(),
            candidates: confirm.candidates.iter().map(CandidateDto::from).collect(),
            more: confirm.more,
        }
    }
}

impl From<&SpokenCandidate> for CandidateDto {
    fn from(candidate: &SpokenCandidate) -> Self {
        Self {
            user_id: candidate.user_id.to_string(),
            display_name: candidate.display_name.clone(),
            username: candidate.username.clone(),
            was: candidate.was.clone(),
        }
    }
}
