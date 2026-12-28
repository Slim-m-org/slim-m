// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `POST /auth/trial` and `POST /account/keep`: a passwordless account, and turning it into a normal one.

use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::response::{IntoResponse, Response};
use serde::Deserialize;

use super::{parse_client_info, parse_install_id, validate_label, validate_username, web_session};
use crate::http::AppState;
use crate::http::error::ApiError;
use crate::http::invites::invite_code_key;
use crate::ids::UserId;
use crate::store::TrialSignupError;

#[derive(Deserialize)]
pub(super) struct TrialRequest {
    invite_code: String,
    username: String,
    #[serde(default)]
    display_name: Option<String>,
    device_name: String,
    #[serde(default)]
    client_kind: Option<String>,
    #[serde(default)]
    client_version: Option<String>,
    #[serde(default)]
    install_id: Option<String>,
}

#[derive(Deserialize)]
pub(super) struct KeepRequest {
    #[serde(default)]
    password: String,
}

const TRIAL_OFF: &str = "this space is not offering trial accounts";

/// Creates a passwordless trial account through an invite that allows one.
pub(super) async fn signup(
    state: AppState,
    parts: Parts,
    req: TrialRequest,
) -> Result<Response, ApiError> {
    validate_username(&req.username)?;
    let display_name = match req.display_name.as_deref().map(str::trim) {
        Some(name) if !name.is_empty() => name,
        _ => req.username.as_str(),
    };
    validate_label(display_name, "display_name must be 1 to 64 characters")?;
    validate_label(&req.device_name, "device_name must be 1 to 64 characters")?;
    let (client_kind, client_version) =
        parse_client_info(req.client_kind.as_deref(), req.client_version.as_deref())?;
    let install_id = parse_install_id(req.install_id.as_deref())?;
    let code = invite_code_key(&req.invite_code);
    crate::http::new_account::ask_at_signup(&state, display_name).await?;

    let mut arrival = super::arrival(&state, &parts, install_id.as_deref());
    let account = match state
        .store
        .register_trial_account(&req.username, display_name, &code, &arrival)
        .await
    {
        Ok(account) => account,
        Err(TrialSignupError::Disabled) => return Err(ApiError::ForbiddenBecause(TRIAL_OFF)),
        Err(TrialSignupError::InviteUnusable) => {
            return Err(ApiError::BadRequest("that invite cannot be used"));
        }
        Err(TrialSignupError::UsernameTaken) => {
            return Err(ApiError::Conflict("username is already taken"));
        }
        Err(TrialSignupError::JoinsPaused) => {
            return Err(ApiError::ForbiddenBecause(super::JOINS_PAUSED));
        }
        Err(TrialSignupError::Full) => {
            return Err(ApiError::ForbiddenBecause(
                "this space has reached its limit of trial accounts",
            ));
        }
        Err(TrialSignupError::Internal(err)) => return Err(err.into()),
    };

    crate::http::invites::announce_spent(&state, &code).await;
    crate::http::joining::registered(&state, account.id, account.held).await;
    let tokens = state
        .store
        .open_session_as(
            account.id,
            &req.device_name,
            client_kind.as_deref(),
            client_version.as_deref(),
            install_id.as_deref(),
        )
        .await?;
    arrival.device_id = Some(tokens.device_id);
    super::note_arrival(&state, account.id, &arrival).await;
    Ok(web_session::session_response(&parts.headers, &tokens))
}

/// Sets a password on a trial account, making it a normal one.
pub(super) async fn keep(
    state: AppState,
    user_id: UserId,
    req: KeepRequest,
) -> Result<Response, ApiError> {
    super::validate_password(&req.password)?;
    let hash = state.auth.hash_password(req.password).await?;
    if !state.store.keep_trial_account(user_id, &hash).await? {
        return Err(ApiError::Conflict("this account is not a trial account"));
    }
    crate::http::joining::profile_changed(&state, user_id).await;
    crate::discord::import::claim_waiting(&state, user_id, &[]).await;
    Ok(StatusCode::NO_CONTENT.into_response())
}
