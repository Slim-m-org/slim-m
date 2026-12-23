// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a poll that could not be created is answered with.

use super::super::error::ApiError;
use crate::store::{CreatePollError, SendError};

impl From<CreatePollError> for ApiError {
    fn from(err: CreatePollError) -> Self {
        match err {
            CreatePollError::IdConflict => SendError::IdConflict.into(),
            CreatePollError::InvalidReplyTarget => SendError::InvalidReplyTarget.into(),
            CreatePollError::SlowMode {
                retry_after_seconds,
            } => ApiError::SlowMode {
                retry_after_seconds,
            },
            CreatePollError::InvalidQuestion => ApiError::BadRequest(
                "a poll question must not be empty and must fit the length limit",
            ),
            CreatePollError::InvalidOptionCount => {
                ApiError::BadRequest("a poll needs between 2 and 10 options")
            }
            CreatePollError::RankedAndSeveral => {
                ApiError::BadRequest("a ranked poll cannot take several votes as well")
            }
            CreatePollError::InvalidOption => {
                ApiError::BadRequest("every poll option must be non-empty and fit the length limit")
            }
            CreatePollError::Internal(err) => err.into(),
        }
    }
}
