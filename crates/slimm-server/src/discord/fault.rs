// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Refusals in Discord's shape, and what a native refusal becomes there.

use axum::Json;
use axum::http::header::{RETRY_AFTER, VIA};
use axum::http::{HeaderName, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use serde_json::json;
use slimm_discord::error::{self, Code, ErrorBody, FieldErrors};

use super::native::Refusal;
use crate::http::private_threads::{TOO_MANY, TOO_MANY_OPEN};
use crate::store::{PutOut, Whose};

/// Whose limit was reached: always the bot's own, never a shared one.
const SCOPE: HeaderName = HeaderName::from_static("x-ratelimit-scope");
const GLOBAL: HeaderName = HeaderName::from_static("x-ratelimit-global");

#[derive(Debug)]
pub(crate) enum Fault {
    Code(Code),
    /// Something wrong with a field of the body or the query.
    Form(FieldErrors),
    Limited {
        retry_after: f64,
    },
    /// Too many calls of any kind.
    Flooded {
        retry_after: f64,
    },
    Broken(anyhow::Error),
}

pub(crate) type Answer<T> = Result<T, Fault>;

impl From<Code> for Fault {
    fn from(code: Code) -> Self {
        Self::Code(code)
    }
}

impl From<FieldErrors> for Fault {
    fn from(errors: FieldErrors) -> Self {
        Self::Form(errors)
    }
}

impl From<anyhow::Error> for Fault {
    fn from(error: anyhow::Error) -> Self {
        match error.downcast::<Refusal>() {
            Ok(refused) => refused.into(),
            Err(error) if error.is::<PutOut>() => error::UNAUTHORIZED.into(),
            Err(error) => Self::Broken(error),
        }
    }
}

impl From<Whose> for Fault {
    fn from(whose: Whose) -> Self {
        match whose {
            Whose::Channel | Whose::Maker | Whose::Server => error::TOO_MANY_THREADS.into(),
            Whose::MakerAll | Whose::All => error::TOO_MANY_THREADS_KEPT.into(),
        }
    }
}

/// A native refusal where nothing more is known about what was asked for.
impl From<Refusal> for Fault {
    fn from(refused: Refusal) -> Self {
        if let Some(seconds) = refused.retry_after_seconds {
            return Self::Limited {
                retry_after: seconds.max(1) as f64,
            };
        }
        match refused.code.as_deref() {
            Some(TOO_MANY_OPEN) => return error::TOO_MANY_THREADS.into(),
            Some(TOO_MANY) => return error::TOO_MANY_THREADS_KEPT.into(),
            _ => {}
        }
        match refused.status {
            StatusCode::UNAUTHORIZED => error::UNAUTHORIZED.into(),
            StatusCode::FORBIDDEN => match refused.code.as_deref() {
                Some("not_author") => error::EDIT_OTHERS_MESSAGE.into(),
                Some("blocked") => error::CANNOT_DM.into(),
                _ => error::MISSING_PERMISSIONS.into(),
            },
            StatusCode::NOT_FOUND => error::NOT_FOUND.into(),
            StatusCode::PAYLOAD_TOO_LARGE => error::FILE_TOO_LARGE.into(),
            StatusCode::TOO_MANY_REQUESTS => Self::Limited { retry_after: 1.0 },
            StatusCode::SERVICE_UNAVAILABLE => error::OVERLOADED.into(),
            status if status.is_client_error() => {
                Self::Form(FieldErrors::one("", "BASE_TYPE_BAD_VALUE", refused.error))
            }
            _ => Self::Broken(refused.into()),
        }
    }
}

/// Names what was missing, where a native 404 only says that something was.
pub(crate) trait OrUnknown<T> {
    fn or_unknown(self, code: Code) -> Answer<T>;
}

impl<T> OrUnknown<T> for Result<T, Refusal> {
    fn or_unknown(self, code: Code) -> Answer<T> {
        self.map_err(|refused| match refused.status {
            StatusCode::NOT_FOUND => code.into(),
            _ => refused.into(),
        })
    }
}

impl<T> OrUnknown<T> for Option<T> {
    fn or_unknown(self, code: Code) -> Answer<T> {
        self.ok_or(Fault::Code(code))
    }
}

fn body(status: u16, body: impl Into<ErrorBody>) -> Response {
    let status = StatusCode::from_u16(status).unwrap_or(StatusCode::BAD_REQUEST);
    (status, Json(body.into())).into_response()
}

impl IntoResponse for Fault {
    fn into_response(self) -> Response {
        match self {
            Self::Code(code) => body(code.status, code),
            Self::Form(errors) => body(error::INVALID_FORM.status, errors.into_body()),
            Self::Broken(error) => {
                tracing::error!(%error, "a Discord-shaped request failed");
                body(error::SERVER_ERROR.status, error::SERVER_ERROR)
            }
            Self::Limited { retry_after } => limited(retry_after, false),
            Self::Flooded { retry_after } => limited(retry_after, true),
        }
    }
}

fn limited(retry_after: f64, global: bool) -> Response {
    let said = json!({
        "code": error::RATE_LIMITED.code,
        "message": error::RATE_LIMITED.message,
        "retry_after": retry_after,
        "global": global,
    });
    let mut reply = (StatusCode::TOO_MANY_REQUESTS, Json(said)).into_response();
    let headers = reply.headers_mut();
    headers.insert(RETRY_AFTER, HeaderValue::from(retry_after.ceil() as u64));
    // Without it discord.py takes the refusal for a ban by a proxy and gives up.
    headers.insert(VIA, HeaderValue::from_static("1.1 slim-m"));
    match global {
        true => headers.insert(GLOBAL, HeaderValue::from_static("true")),
        false => headers.insert(SCOPE, HeaderValue::from_static("user")),
    };
    reply
}
