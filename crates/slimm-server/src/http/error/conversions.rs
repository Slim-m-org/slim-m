// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How what a lower layer answers, or axum refuses, becomes an [`ApiError`].

use std::error::Error as StdError;

use axum::extract::rejection::{BytesRejection, JsonRejection, QueryRejection};
use axum::http::StatusCode;

use super::ApiError;
use crate::auth::HashError;
use crate::db::second_place;
use crate::full_disk;
use crate::store::{
    ChannelGone, CreateChannelError, CreateRoleError, NoPlaceToReopen, OpenError, PushError,
    PutOut, SendError,
};

/// The rejection's own explanation one layer in, skipping axum's added
/// wrapper text (`"Failed to ... : "`) to reach what the parser itself named:
/// a missing field or a syntax position, never the request body or a Rust
/// type path.
fn rejection_detail(err: &(dyn StdError + 'static)) -> String {
    match err.source() {
        Some(source) => source.to_string(),
        None => err.to_string(),
    }
}

/// Oversized-body rejections keep their distinct status; everything else
/// about a malformed extractor is a 400 with the parser's own detail.
fn from_rejection(status: StatusCode, detail: String) -> ApiError {
    if status == StatusCode::PAYLOAD_TOO_LARGE {
        ApiError::PayloadTooLarge
    } else {
        ApiError::BadRequestDetail(detail)
    }
}

impl From<JsonRejection> for ApiError {
    fn from(rejection: JsonRejection) -> Self {
        from_rejection(rejection.status(), rejection_detail(&rejection))
    }
}

impl From<QueryRejection> for ApiError {
    fn from(rejection: QueryRejection) -> Self {
        from_rejection(rejection.status(), rejection_detail(&rejection))
    }
}

impl From<BytesRejection> for ApiError {
    fn from(rejection: BytesRejection) -> Self {
        from_rejection(rejection.status(), rejection_detail(&rejection))
    }
}

impl From<anyhow::Error> for ApiError {
    fn from(err: anyhow::Error) -> Self {
        // Every kind of message is stored by one insert, so that is where a bot's is refused.
        if let Some(NoPlaceToReopen(whose)) = err.downcast_ref() {
            return crate::http::private_threads::too_many(*whose);
        }
        if err.is::<PutOut>() {
            return ApiError::bad_token("token_invalid");
        }
        if second_place::is_refusal(&err) {
            return ApiError::cannot_save();
        }
        if full_disk::is_cause_of(&err) {
            // A used up quota and a disk that fails look the same to SQLite, so it has to be in the log.
            tracing::warn!(error = %err, "nothing could be written");
            return ApiError::cannot_save();
        }
        if err.is::<ChannelGone>() {
            return ApiError::NotFound("channel not found");
        }
        if crate::store::is_busy(&err) {
            tracing::warn!(
                error = format!("{err:#}"),
                "a request waited too long for the database"
            );
            return ApiError::Unavailable;
        }
        tracing::error!(error = %err, "request failed");
        ApiError::Internal
    }
}

impl From<HashError> for ApiError {
    fn from(err: HashError) -> Self {
        match err {
            // Shed load past the hashing deadline instead of hanging the caller.
            HashError::Busy => ApiError::Unavailable,
            HashError::Internal(e) => {
                tracing::error!(error = %e, "password hashing failed");
                ApiError::Internal
            }
        }
    }
}

impl From<crate::ratelimit::RetryAfter> for ApiError {
    fn from(wait: crate::ratelimit::RetryAfter) -> Self {
        ApiError::RateLimited {
            retry_after_seconds: wait.0,
        }
    }
}

impl From<CreateChannelError> for ApiError {
    fn from(err: CreateChannelError) -> Self {
        match err {
            CreateChannelError::IdConflict => {
                ApiError::Conflict("channel id already used by a dm or a thread")
            }
            CreateChannelError::Deleted => {
                ApiError::Conflict("that channel id belonged to a channel that was deleted")
            }
            CreateChannelError::UnknownCategory => {
                ApiError::BadRequest("category_id must name a category that exists")
            }
            CreateChannelError::MissingEveryoneRole => {
                tracing::error!("private channel create found no @everyone role");
                ApiError::Internal
            }
            CreateChannelError::Internal(e) => e.into(),
        }
    }
}

impl From<CreateRoleError> for ApiError {
    fn from(err: CreateRoleError) -> Self {
        match err {
            CreateRoleError::IdConflict => {
                ApiError::Conflict("role id already used by the @everyone role")
            }
            CreateRoleError::NameTaken => ApiError::Conflict(crate::http::roles::ROLE_NAME_TAKEN),
            CreateRoleError::Internal(e) => e.context("role create failed").into(),
        }
    }
}

impl From<SendError> for ApiError {
    fn from(err: SendError) -> Self {
        match err {
            SendError::IdConflict => ApiError::Conflict("message id already used"),
            SendError::ForwardSourceGone => {
                ApiError::BadRequest("forwarded_from_id must name a live message you can see")
            }
            SendError::AttachmentNotFound => {
                ApiError::BadRequest("attachment not found; upload it first")
            }
            SendError::InvalidReplyTarget => ApiError::BadRequest(
                "reply_to_id must name a live or deleted message in this channel",
            ),
            SendError::SlowMode {
                retry_after_seconds,
            } => ApiError::SlowMode {
                retry_after_seconds,
            },
            SendError::Internal(e) => e.context("message send failed").into(),
        }
    }
}

impl From<PushError> for ApiError {
    fn from(err: PushError) -> Self {
        match err {
            // The caller's device vanished mid-request: signed out elsewhere, or the account deleted.
            PushError::NotFound => ApiError::NotFound("device not found"),
            PushError::Internal(e) => e.context("push registration failed").into(),
        }
    }
}

impl From<OpenError> for ApiError {
    fn from(err: OpenError) -> Self {
        match err {
            // The account vanished mid-login; treat it as a failed credential.
            OpenError::AccountGone => ApiError::Unauthorized,
            // 403 because the credentials were right; retrying cannot help.
            OpenError::Removed => {
                ApiError::ForbiddenBecause("you have been removed from this server")
            }
            OpenError::Internal(e) => e.context("opening a session failed").into(),
        }
    }
}
