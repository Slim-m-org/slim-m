// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A poll as a bot asks for it.

use serde::{Deserialize, Serialize};

use crate::emoji::PartialEmoji;

pub const QUESTION_MAX: usize = 300;
pub const ANSWER_MAX: usize = 55;
/// Used when a body names no length.
pub const DEFAULT_HOURS: f64 = 24.0;
/// 32 days.
pub const MAX_HOURS: f64 = 768.0;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct PollRequest {
    pub question: PollMedia,
    pub answers: Vec<PollAnswer>,
    /// In hours. discord.py divides seconds by 3600, so a whole number comes as `2.0`.
    pub duration: Option<f64>,
    pub allow_multiselect: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct PollAnswer {
    pub poll_media: PollMedia,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct PollMedia {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub emoji: Option<PartialEmoji>,
}
