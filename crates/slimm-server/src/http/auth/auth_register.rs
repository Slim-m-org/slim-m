// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Registering an account with a password, and where a sign-in comes from.

use axum::Extension;
use axum::extract::State;
use axum::http::request::Parts;
use axum::response::Response;
use serde::Deserialize;

use super::{
    INVITE_REQUIRED, JOINS_PAUSED, parse_client_info, parse_install_id, validate_label,
    validate_password, validate_username, web_session,
};
use crate::http::AppState;
use crate::http::claim_token::ClaimToken;
use crate::http::error::ApiError;
use crate::http::extract::{Json, PASSWORD, RateLimited};
use crate::http::invites::invite_code_key;
use crate::ids::UserId;
use crate::store::{Arrival, JoinPolicy, RegisterError};

#[derive(Deserialize)]
pub(super) struct RegisterRequest {
    username: String,
    /// Absent or blank falls back to the username; the profile step sets one later.
    #[serde(default)]
    display_name: Option<String>,
    password: String,
    device_name: String,
    /// Required once the deployment has been claimed; ignored before that,
    /// since the first account is the one that claims it and there is nobody
    /// to have issued a code yet.
    #[serde(default)]
    invite_code: Option<String>,
    /// `SLIMM_CLAIM_TOKEN`, needed only while the server has no owner and the variable is set.
    #[serde(default)]
    claim_token: Option<String>,
    /// Coarse client kind ("ios"/"android"/"desktop"/"web") and app version,
    /// for the devices list; both absent on a client older than this field.
    #[serde(default)]
    client_kind: Option<String>,
    #[serde(default)]
    client_version: Option<String>,
    /// A random id the client generates once per install, so signing in again
    /// replaces that install's session instead of adding a device.
    #[serde(default)]
    install_id: Option<String>,
}

/// Creates an account.
///
/// Open only until the deployment is claimed; after that, joining is by
/// invitation, which [`crate::store::Store::register_account`] applies in the
/// same transaction as the account insert. The "no code at all" case is
/// answered before hashing, so the cheapest way to hammer this endpoint does
/// not also buy an Argon2id run per attempt.
///
/// The first account to register also claims an unclaimed deployment, seeding
/// the @everyone and admin roles, a general channel and, with calls set up, a voice one. Without that a fresh
/// server has no roles and no channels, so nobody could do anything.
pub(super) async fn register(
    _limited: RateLimited<PASSWORD>,
    State(state): State<AppState>,
    parts: Parts,
    claim: Option<Extension<ClaimToken>>,
    Json(req): Json<RegisterRequest>,
) -> Result<Response, ApiError> {
    validate_username(&req.username)?;
    validate_password(&req.password)?;
    let display_name = match req.display_name.as_deref().map(str::trim) {
        Some(name) if !name.is_empty() => name,
        _ => req.username.as_str(),
    };
    validate_label(display_name, "display_name must be 1 to 64 characters")?;
    validate_label(&req.device_name, "device_name must be 1 to 64 characters")?;
    let (client_kind, client_version) =
        parse_client_info(req.client_kind.as_deref(), req.client_version.as_deref())?;
    let install_id = parse_install_id(req.install_id.as_deref())?;

    let invite_code = req
        .invite_code
        .as_deref()
        .map(invite_code_key)
        .filter(|c| !c.is_empty());
    // Asked before the claim can happen; a claimed server never goes back to unclaimed.
    if let Some(Extension(claim)) = claim
        && !state.store.is_bootstrapped().await?
    {
        claim.require(req.claim_token.as_deref())?;
    }
    // Before hashing, so a doomed request costs no Argon2id run; the store checks again in its write.
    if invite_code.is_none()
        && state.store.is_bootstrapped().await?
        && state.store.join_policy().await? == JoinPolicy::Invite
    {
        return Err(ApiError::BadRequest(INVITE_REQUIRED));
    }

    crate::http::new_account::ask_at_signup(&state, display_name).await?;
    let hash = state.auth.hash_password(req.password).await?;
    let mut arrival = arrival(&state, &parts, install_id.as_deref());
    let account = match state
        .store
        .register_arrival(
            &req.username,
            display_name,
            &hash,
            (invite_code.as_deref(), &arrival),
            state.voice.is_enabled(),
        )
        .await
    {
        Ok(account) => account,
        Err(RegisterError::UsernameTaken) => {
            return Err(ApiError::Conflict("username is already taken"));
        }
        // Claimed since the check above, so this registration needs a code after all.
        Err(RegisterError::InviteRequired) => return Err(ApiError::BadRequest(INVITE_REQUIRED)),
        Err(RegisterError::InviteUnusable) => {
            return Err(ApiError::BadRequest("that invite cannot be used"));
        }
        Err(RegisterError::JoinsPaused) => {
            return Err(ApiError::ForbiddenBecause(JOINS_PAUSED));
        }
        Err(RegisterError::Internal(err)) => return Err(err.into()),
    };

    if let Some(code) = &invite_code {
        crate::http::invites::announce_spent(&state, code).await;
    }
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
    note_arrival(&state, account.id, &arrival).await;
    Ok(web_session::session_response(&parts.headers, &tokens))
}

/// Where a request comes from, for the check on people who return after a ban.
pub(in crate::http) fn arrival(
    state: &AppState,
    parts: &Parts,
    install_id: Option<&str>,
) -> Arrival {
    Arrival {
        address: crate::http::extract::public_address(parts, &state.limiter),
        install_id: install_id.map(str::to_owned),
        device_id: None,
    }
}

/// Never keeps anybody from signing in.
pub(in crate::http) async fn note_arrival(state: &AppState, user: UserId, arrival: &Arrival) {
    if let Err(err) = state.store.note_arrival(user, arrival).await {
        tracing::warn!(error = %err, "could not note where a sign-in came from");
    }
}
