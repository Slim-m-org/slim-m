// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The shared HTTP error type and its status mapping. Every route returns this
//! so error responses are uniform across the API, and so do axum's own
//! extractor rejections (malformed JSON, a bad query string, an oversized
//! body): [`super::extract::Json`], [`super::extract::Query`] and
//! [`super::extract::Bytes`] map them here rather than leaving axum's default
//! plain-text body.

use std::borrow::Cow;
use std::error::Error as StdError;

use axum::Json;
use axum::extract::rejection::{BytesRejection, JsonRejection, QueryRejection};
use axum::http::header::{RETRY_AFTER, WWW_AUTHENTICATE};
use axum::http::{HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use serde::Serialize;

use crate::auth::HashError;
use crate::db::second_place;
use crate::full_disk;
use crate::permissions::Permissions;
use crate::store::{
    ChannelGone, CreateChannelError, CreateRoleError, NoPlaceToReopen, OpenError, PushError,
    PutOut, SendError,
};

/// The fixed body a 500 always carries, never a stack trace or type path.
///
/// Named rather than inlined so a unit test can cross-check it against
/// `tests/fixtures/onboarding_error_strings.json`, the fixture the client's
/// own onboarding snapshot tests read so their fixture text cannot drift
/// from what a real 500 actually sends.
const INTERNAL_ERROR_MESSAGE: &str = "internal error";

pub(crate) enum ApiError {
    BadRequest(&'static str),
    /// Like [`ApiError::BadRequest`], but the message names something only
    /// known at request time (a missing field, an unparsable query key) and
    /// so cannot be `&'static str`.
    BadRequestDetail(String),
    Unauthorized,
    Forbidden,
    /// A write refused because it would grant permission bits the caller does
    /// not hold. Carries those bits so the client can name them.
    MissingPermissions(Permissions),
    /// A refusal because the caller lacks these bits, named in the body's `missing`.
    ///
    /// Unlike [`ApiError::MissingPermissions`] it is not a grant escalation, so it leaves
    /// `missing_permissions` unset and a client never reads it as "you cannot grant".
    Lacks(Permissions),
    /// A refusal for a reason worth telling the caller, where "insufficient permissions" would mislead.
    ForbiddenBecause(&'static str),
    /// Like [`ApiError::ForbiddenBecause`], where a module supplied the reason.
    ForbiddenDetail(String),
    /// A refusal with a stable `code` beside its sentence, so a client never reads the sentence.
    Coded {
        status: StatusCode,
        message: &'static str,
        code: &'static str,
    },
    /// Like [`ApiError::Coded`], for what works again after a while.
    Later {
        status: StatusCode,
        message: &'static str,
        code: &'static str,
        retry_after_seconds: i64,
    },
    /// A command that cannot run; its text belongs back in the composer, not in the channel.
    CommandRefused {
        status: StatusCode,
        message: String,
    },
    /// A write refused because the caller is timed out, with when it lifts and why.
    TimedOut {
        until: i64,
        reason: Option<String>,
    },
    /// What an account cannot do in its first hours, with the seconds left; see `super::new_account`.
    NewAccount(String, i64),
    NotFound(&'static str),
    Conflict(&'static str),
    /// Like [`ApiError::Conflict`], naming the other party, which is only known at request time.
    ConflictDetail(String),
    /// A 400 or 409 about one entry of a batch request: the sentence, plus the
    /// entry's index and a stable reason so a client can mark that entry
    /// without reading the sentence.
    AtItem {
        status: StatusCode,
        message: String,
        index: usize,
        code: &'static str,
        /// Every refused entry, this one first, so a caller can fix them all in one go.
        items: Vec<RefusedItem>,
        /// The bits this entry's refusal lacked, named in the body's `missing`.
        missing: Option<Permissions>,
    },
    TooManyRequests,
    /// The rate limiter refused; says how long until the bucket has a token.
    RateLimited {
        retry_after_seconds: u64,
    },
    /// A fresh send arrived before the channel's slow-mode interval elapsed
    /// since the author's own last message here. Carries how many seconds
    /// are left, echoed both as a `Retry-After` header (the same header
    /// [`ApiError::TooManyRequests`] leaves unset today, per
    /// `client_transport.dart`'s own forward-compatible parsing of it) and in
    /// the body, so a client with no header support still gets a number to
    /// count down from.
    SlowMode {
        retry_after_seconds: i64,
    },
    /// The deployment does not offer this feature at all, as opposed to
    /// offering it and being briefly unable to serve it. Distinct from
    /// [`ApiError::Unavailable`] so a client can hide the feature rather than
    /// showing it and retrying forever.
    NotConfigured(&'static str),
    Unavailable,
    PayloadTooLarge,
    /// The deployment has no room left for what this would store.
    ///
    /// Deliberately not [`ApiError::PayloadTooLarge`], which already means "your
    /// file is over the per-upload limit". An operator reading a user's
    /// screenshot needs to tell "make it smaller" apart from "the volume is
    /// full", and the two have different fixes: one is the sender's, the other
    /// is the operator's.
    InsufficientStorage,
    /// A trusted upstream (the Dock's module registry) was reached but
    /// returned data this server refuses to trust: malformed, oversized, or
    /// otherwise not what the wire contract promises. Distinct from
    /// [`ApiError::BadRequest`], which is the caller's own doing, and from
    /// [`ApiError::Internal`], which is this server's own bug.
    UpstreamInvalid(String),
    Internal,
}

/// One refused entry of a batch, as an error body's `items` lists it.
#[derive(Serialize)]
pub(crate) struct RefusedItem {
    pub(crate) index: usize,
    pub(crate) code: &'static str,
    pub(crate) error: String,
}

#[derive(Serialize)]
struct ErrorBody {
    error: Cow<'static, str>,
    /// Only [`ApiError::SlowMode`], [`ApiError::RateLimited`] and [`ApiError::Later`] set this; every other variant omits the
    /// field entirely rather than sending `null`.
    #[serde(skip_serializing_if = "Option::is_none")]
    retry_after_seconds: Option<i64>,
    /// Only [`ApiError::MissingPermissions`] sets this: the refused bits.
    #[serde(skip_serializing_if = "Option::is_none")]
    missing_permissions: Option<i64>,
    /// Only [`ApiError::Lacks`] and an [`ApiError::AtItem`] built from one set this: the names of the bits the caller lacked.
    #[serde(skip_serializing_if = "Option::is_none")]
    missing: Option<Vec<&'static str>>,
    /// Only [`ApiError::AtItem`] sets these two: the zero-based entry and why.
    #[serde(skip_serializing_if = "Option::is_none")]
    item_index: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    item_code: Option<&'static str>,
    /// Only [`ApiError::AtItem`] sets this: every refused entry, `item_index` first.
    #[serde(skip_serializing_if = "Option::is_none")]
    items: Option<Vec<RefusedItem>>,
    /// Only [`ApiError::Coded`], [`ApiError::Later`] and [`ApiError::TimedOut`] set this: why, as a stable word.
    #[serde(skip_serializing_if = "Option::is_none")]
    code: Option<&'static str>,
    /// Only [`ApiError::TimedOut`] sets these two: when the timeout lifts, and its reason if given.
    #[serde(skip_serializing_if = "Option::is_none")]
    timed_out_until: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    timeout_reason: Option<String>,
}

/// The `code` of an [`ApiError::TimedOut`]; mirrors `ForbiddenException.timedOutCode` in the client.
const TIMED_OUT_CODE: &str = "timed_out";

/// The `code` of an [`ApiError::CommandRefused`]; the client's `commandRefusedCode`.
const COMMAND_REFUSED_CODE: &str = "command_refused";

/// The `error` text every 401 carries; the `code` beside it is what tells the cases apart.
const INVALID_CREDENTIALS: &str = "invalid credentials";

impl ApiError {
    /// A 401 for a token that is no longer good: `token_expired` or `token_invalid` for a bearer
    /// token, one of the `session_*` words or `account_deleted` for a refresh token.
    pub(crate) fn bad_token(code: &'static str) -> Self {
        ApiError::Coded {
            status: StatusCode::UNAUTHORIZED,
            message: INVALID_CREDENTIALS,
            code,
        }
    }

    /// The second host cannot be reached, so nothing new could be safe; reading goes on.
    pub(crate) fn cannot_save() -> Self {
        ApiError::Later {
            status: StatusCode::SERVICE_UNAVAILABLE,
            message: "nothing can be saved right now, try again shortly",
            code: "cannot_save_now",
            retry_after_seconds: 2,
        }
    }

    /// The same refusal, marked as one about a typed command.
    pub(crate) fn about_a_command(self) -> Self {
        let (status, message) = match self {
            ApiError::BadRequest(message) => (StatusCode::BAD_REQUEST, message.to_owned()),
            ApiError::BadRequestDetail(message) => (StatusCode::BAD_REQUEST, message),
            other => return other,
        };
        ApiError::CommandRefused { status, message }
    }

    /// A 401 for a sign-in that did not verify, whatever the reason.
    pub(crate) fn bad_credentials() -> Self {
        ApiError::Coded {
            status: StatusCode::UNAUTHORIZED,
            message: INVALID_CREDENTIALS,
            code: "bad_credentials",
        }
    }
}

impl IntoResponse for ApiError {
    fn into_response(mut self) -> Response {
        let items = match &mut self {
            ApiError::AtItem { items, .. } => Some(std::mem::take(items)),
            _ => None,
        };
        let retry_after_seconds = match &self {
            ApiError::SlowMode {
                retry_after_seconds,
            }
            | ApiError::Later {
                retry_after_seconds,
                ..
            } => Some(*retry_after_seconds),
            ApiError::RateLimited {
                retry_after_seconds,
            } => i64::try_from(*retry_after_seconds).ok(),
            ApiError::NewAccount(_, left) => Some(*left),
            _ => None,
        };
        let missing_permissions = match &self {
            ApiError::MissingPermissions(bits) => Some(bits.bits()),
            _ => None,
        };
        let missing = match &self {
            ApiError::Lacks(bits) => Some(*bits),
            ApiError::AtItem { missing, .. } => *missing,
            _ => None,
        }
        .map(crate::permissions::names::names_of);
        let (item_index, item_code) = match &self {
            ApiError::AtItem { index, code, .. } => (Some(*index), Some(*code)),
            _ => (None, None),
        };
        let code = match &self {
            ApiError::Coded { code, .. } | ApiError::Later { code, .. } => Some(*code),
            ApiError::TimedOut { .. } => Some(TIMED_OUT_CODE),
            ApiError::CommandRefused { .. } => Some(COMMAND_REFUSED_CODE),
            ApiError::NewAccount(..) => Some("new_account"),
            _ => None,
        };
        let (timed_out_until, timeout_reason) = match &self {
            ApiError::TimedOut { until, reason } => (Some(*until), reason.clone()),
            _ => (None, None),
        };
        let (status, error): (StatusCode, Cow<'static, str>) = match self {
            ApiError::BadRequest(message) => (StatusCode::BAD_REQUEST, message.into()),
            ApiError::BadRequestDetail(message) => (StatusCode::BAD_REQUEST, message.into()),
            ApiError::Unauthorized => (StatusCode::UNAUTHORIZED, INVALID_CREDENTIALS.into()),
            ApiError::Forbidden | ApiError::Lacks(_) => {
                (StatusCode::FORBIDDEN, "insufficient permissions".into())
            }
            ApiError::MissingPermissions(_) => (
                StatusCode::FORBIDDEN,
                "cannot grant a permission you do not hold".into(),
            ),
            ApiError::ForbiddenBecause(message) => (StatusCode::FORBIDDEN, message.into()),
            ApiError::TimedOut { .. } => (StatusCode::FORBIDDEN, "you are timed out".into()),
            ApiError::NewAccount(message, _) => (StatusCode::BAD_REQUEST, message.into()),
            ApiError::NotFound(message) => (StatusCode::NOT_FOUND, message.into()),
            ApiError::Conflict(message) => (StatusCode::CONFLICT, message.into()),
            ApiError::ForbiddenDetail(message) => (StatusCode::FORBIDDEN, message.into()),
            ApiError::ConflictDetail(message) => (StatusCode::CONFLICT, message.into()),
            ApiError::CommandRefused { status, message } => (status, message.into()),
            ApiError::AtItem {
                status, message, ..
            } => (status, message.into()),
            ApiError::Coded {
                status, message, ..
            }
            | ApiError::Later {
                status, message, ..
            } => (status, message.into()),
            ApiError::TooManyRequests => {
                (StatusCode::TOO_MANY_REQUESTS, "slow down and retry".into())
            }
            ApiError::RateLimited { .. } => {
                (StatusCode::TOO_MANY_REQUESTS, "slow down and retry".into())
            }
            ApiError::SlowMode {
                retry_after_seconds,
            } => (
                StatusCode::TOO_MANY_REQUESTS,
                format!("slow mode: wait {retry_after_seconds}s before sending again").into(),
            ),
            ApiError::NotConfigured(message) => (StatusCode::NOT_IMPLEMENTED, message.into()),
            ApiError::Unavailable => (
                StatusCode::SERVICE_UNAVAILABLE,
                "server busy, retry shortly".into(),
            ),
            ApiError::PayloadTooLarge => (
                StatusCode::PAYLOAD_TOO_LARGE,
                "request body exceeds the size limit".into(),
            ),
            ApiError::InsufficientStorage => (
                StatusCode::INSUFFICIENT_STORAGE,
                "this deployment has no storage left for new uploads".into(),
            ),
            ApiError::UpstreamInvalid(message) => (StatusCode::BAD_GATEWAY, message.into()),
            ApiError::Internal => (
                StatusCode::INTERNAL_SERVER_ERROR,
                INTERNAL_ERROR_MESSAGE.into(),
            ),
        };
        let mut response = (
            status,
            Json(ErrorBody {
                error,
                retry_after_seconds,
                missing_permissions,
                missing,
                item_index,
                item_code,
                items,
                code,
                timed_out_until,
                timeout_reason,
            }),
        )
            .into_response();
        if code.is_some_and(|code| code.starts_with("token_")) && status == StatusCode::UNAUTHORIZED
        {
            response.headers_mut().insert(
                WWW_AUTHENTICATE,
                HeaderValue::from_static(r#"Bearer error="invalid_token""#),
            );
        }
        if let Some(seconds) = retry_after_seconds
            && let Ok(value) = seconds.to_string().parse()
        {
            response.headers_mut().insert(RETRY_AFTER, value);
        }
        response
    }
}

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
            return super::private_threads::too_many(*whose);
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
            CreateRoleError::NameTaken => ApiError::Conflict(super::roles::ROLE_NAME_TAKEN),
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
            // The caller's own device vanished mid-request (signed out from
            // elsewhere, or the account was deleted concurrently).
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

#[cfg(test)]
mod tests {
    /// Cross-checked against the same string in `client/packages/app/test/
    /// support/onboarding_error_strings.dart`, both read from `tests/
    /// fixtures/onboarding_error_strings.json` - editing the wire text
    /// on one side without the other fails whichever side the fixture
    /// no longer matches.
    #[test]
    fn internal_error_message_matches_the_shared_onboarding_fixture() {
        let fixture = load_fixture();
        assert_eq!(super::INTERNAL_ERROR_MESSAGE, fixture.internal_error);
    }

    #[derive(serde::Deserialize)]
    struct OnboardingErrorStrings {
        internal_error: String,
    }

    fn load_fixture() -> OnboardingErrorStrings {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("tests/fixtures/onboarding_error_strings.json");
        let raw = std::fs::read_to_string(&path)
            .unwrap_or_else(|e| panic!("reading {}: {e}", path.display()));
        serde_json::from_str(&raw).expect("onboarding_error_strings.json must be valid JSON")
    }
}
