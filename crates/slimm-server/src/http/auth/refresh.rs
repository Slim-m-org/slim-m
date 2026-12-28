// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `POST /auth/refresh`: rotates a session from the body's token or, for a web client, its cookie.

use axum::http::HeaderMap;
use axum::http::request::Parts;
use axum::response::{IntoResponse, Response};
use serde::Deserialize;

use super::parse_client_info;
use super::web_session;
use crate::http::AppState;
use crate::http::error::ApiError;
use crate::http::session_revocation::sessions_revoked_by_id;
use crate::ids::UserId;
use crate::store::{Arrival, RefreshDenial, RefreshOutcome};

/// The browser sent no cookie for the account it named, or one holding another account's token.
const COOKIE_MISSING: &str = "session_cookie_missing";

#[derive(Deserialize)]
pub(super) struct RefreshRequest {
    /// Absent from a web client, whose token rides in the cookie.
    #[serde(default)]
    refresh_token: Option<String>,
    #[serde(default)]
    client_kind: Option<String>,
    #[serde(default)]
    client_version: Option<String>,
}

/// Rotates a session from the body's refresh token or, for a web client, from its cookie.
pub(super) async fn rotate(
    state: &AppState,
    parts: &Parts,
    req: RefreshRequest,
) -> Result<Response, ApiError> {
    let headers = &parts.headers;
    let (kind, version) =
        parse_client_info(req.client_kind.as_deref(), req.client_version.as_deref())?;
    let web = web_session::requested(headers);
    let account = web_session::account(headers);
    let (token, from_cookie) = match (req.refresh_token, web) {
        (Some(token), false) => (token, false),
        (None, false) => {
            return Err(ApiError::BadRequestDetail(
                "missing field `refresh_token`".to_owned(),
            ));
        }
        (Some(token), true) if !token.is_empty() => (token, false),
        (_, true) => match account.and_then(|id| web_session::read_cookie(headers, id)) {
            Some(token) => (token, true),
            None => {
                tracing::info!(account = ?account, reason = "no cookie", "refresh rejected");
                return Ok(refused(headers, None, COOKIE_MISSING));
            }
        },
    };
    let cookie_account = if from_cookie { account } else { None };
    if let Some(claimed) = cookie_account {
        // A cookie planted under another account's name is refused before it spends anything.
        let owner = state.store.refresh_token_owner(&token).await?;
        if owner.is_some_and(|owner| owner != claimed) {
            tracing::info!(account = %claimed, reason = "another account's cookie", "refresh rejected");
            return Ok(refused(headers, cookie_account, COOKIE_MISSING));
        }
    }
    let outcome = state
        .store
        .rotate_refresh_reporting(&token, kind.as_deref(), version.as_deref())
        .await?;
    match outcome {
        RefreshOutcome::Rotated(tokens) => {
            tracing::debug!(user_id = %tokens.user_id, device_id = %tokens.device_id, "auth: session refreshed");
            if let Err(err) = state
                .store
                .touch_trial_account(tokens.user_id, crate::store::now_ms())
                .await
            {
                tracing::warn!(error = %err, "could not record a trial account visit");
            }
            let arrival = Arrival {
                device_id: Some(tokens.device_id),
                ..super::arrival(state, parts, None)
            };
            super::note_arrival(state, tokens.user_id, &arrival).await;
            Ok(web_session::session_response(headers, &tokens))
        }
        RefreshOutcome::Denied(denial) => {
            let spent_cookie = cookie_account.filter(|_| ends_for_good(denial));
            Ok(refused(headers, spent_cookie, denial_code(denial)))
        }
        RefreshOutcome::Reused(session_id) => {
            sessions_revoked_by_id(state, vec![session_id]);
            Ok(refused(headers, cookie_account, "session_reused"))
        }
    }
}

/// The word a client reads to decide whether its sign-in is over (decision 0162).
fn denial_code(denial: RefreshDenial) -> &'static str {
    match denial {
        RefreshDenial::Unknown => "session_unknown",
        RefreshDenial::DeviceRemoved | RefreshDenial::Revoked => "session_signed_out",
        RefreshDenial::AccountDeleted => "account_deleted",
        RefreshDenial::Expired => "session_expired",
    }
}

/// Whether no later state of this server can accept the token again, so its cookie may go.
///
/// A token this database does not know may be known again once the right one is mounted, and one
/// that reads as expired may be live once the clock is set; the browser drops a cookie at its own
/// `Max-Age` anyway.
fn ends_for_good(denial: RefreshDenial) -> bool {
    !matches!(denial, RefreshDenial::Unknown | RefreshDenial::Expired)
}

/// A 401 naming why, which also drops the cookie of `account` so it stops being presented.
fn refused(headers: &HeaderMap, account: Option<UserId>, code: &'static str) -> Response {
    let response = ApiError::bad_token(code).into_response();
    match account {
        Some(user_id) => web_session::clearing(headers, user_id, response),
        None => response,
    }
}
