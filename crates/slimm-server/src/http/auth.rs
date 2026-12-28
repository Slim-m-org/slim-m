// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Auth HTTP routes: register, login, refresh, connect-ticket, and logout.
//!
//! The durable mechanics live in [`crate::store`] and [`crate::auth`]; this
//! module is the thin REST skin over them, plus input validation, the bearer
//! extractor, and the error-to-status mapping.

use axum::extract::{DefaultBodyLimit, State};
use axum::http::request::Parts;
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::{delete, post};
use axum::{Extension, Router};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::claim_token::ClaimToken;
use super::device_client_info::validate_client_info;
use super::error::ApiError;
use super::extract::{
    Authed, AuthedLimited, INVITE_CHECK, Json, PASSWORD, REFRESH, RateLimited, WRITE, enforce,
    limit_key,
};
use super::invites::invite_code_key;
use super::session_revocation::sessions_revoked;
use crate::hub::Event;
use crate::ids::UserId;
use crate::ratelimit::Class;
use crate::store::DeleteAccountError;
use crate::store::{IssuedTokens, JoinPolicy, RegisterError};

/// Auth payloads are a handful of short fields; cap the body well below any
/// realistic request so an oversized body is rejected before it is buffered.
const AUTH_BODY_LIMIT: usize = 4 * 1024;

/// Said the same way whether the code was missing up front or the deployment
/// was claimed mid-request, so the client has one string to react to.
const INVITE_REQUIRED: &str = "an invite code is required to join this server";
const JOINS_PAUSED: &str = "this space is not taking new members right now";

/// The auth routes, mounted by [`super::router`].
pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/auth/register", post(register))
        .route("/auth/trial", post(create_trial))
        .route("/account/keep", post(keep_trial))
        .route("/auth/login", post(login))
        .route("/auth/username/check", post(check_username))
        .route("/auth/refresh", post(refresh))
        .route("/auth/ws-ticket", post(ws_ticket))
        .route("/auth/logout", post(logout))
        .route("/account", delete(delete_account))
        .layer(DefaultBodyLimit::max(AUTH_BODY_LIMIT))
}

// --- Wire types ---

#[derive(Deserialize)]
struct RegisterRequest {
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

#[derive(Deserialize)]
struct UsernameCheckRequest {
    username: String,
}

#[derive(Serialize)]
struct UsernameCheckResponse {
    exists: bool,
}

#[derive(Deserialize)]
struct LoginRequest {
    username: String,
    password: String,
    device_name: String,
    /// See `RegisterRequest::client_kind`/`client_version`.
    #[serde(default)]
    client_kind: Option<String>,
    #[serde(default)]
    client_version: Option<String>,
    /// A random id the client generates once per install, so signing in again
    /// replaces that install's session instead of adding a device.
    #[serde(default)]
    install_id: Option<String>,
}

/// A session token alone never deletes an account: it needs the password, and a
/// current code while a second factor is on (decision 0048).
#[derive(Deserialize)]
struct DeleteAccountRequest {
    #[serde(default)]
    password: Option<String>,
    #[serde(default)]
    code: Option<String>,
}

/// Shared with [`super::totp`], which mints the same pair once a sign-in has
/// met its second factor.
#[derive(Serialize)]
pub(super) struct TokenResponse {
    user_id: String,
    access_token: String,
    /// Left out for a web client: its token is in an HttpOnly cookie.
    #[serde(skip_serializing_if = "Option::is_none")]
    refresh_token: Option<String>,
    access_expires_at: i64,
}

/// What `login` answers with, since an account with a second factor gets a
/// challenge instead of a session.
///
/// Two response codes rather than one shape with optional token fields: a
/// reader that has always been able to count on `access_token` being there
/// should keep being able to, and `202 Accepted` says exactly what happened -
/// the password was accepted and the sign-in is not finished.
enum LoginOutcome {
    Tokens(Response),
    Challenge(super::totp::ChallengeResponse),
}

impl axum::response::IntoResponse for LoginOutcome {
    fn into_response(self) -> axum::response::Response {
        match self {
            LoginOutcome::Tokens(response) => response,
            LoginOutcome::Challenge(challenge) => challenge.into_response(),
        }
    }
}

#[derive(Serialize)]
struct TicketResponse {
    ticket: String,
    expires_at: i64,
}

/// Validates the `client_kind`/`client_version` pair register and login both
/// accept, so neither handler repeats the same two `validate_client_info`
/// calls.
fn parse_client_info(
    kind: Option<&str>,
    version: Option<&str>,
) -> Result<(Option<String>, Option<String>), ApiError> {
    Ok((
        kind.map(|v| validate_client_info(v, 16))
            .transpose()?
            .flatten(),
        version
            .map(|v| validate_client_info(v, 32))
            .transpose()?
            .flatten(),
    ))
}

/// Bounds `install_id` to what a client-minted UUID looks like, so it is
/// safe to hash and never carries anything surprising into a log.
pub(super) fn parse_install_id(value: Option<&str>) -> Result<Option<String>, ApiError> {
    let Some(value) = value.map(str::trim).filter(|v| !v.is_empty()) else {
        return Ok(None);
    };
    let ok = (8..=64).contains(&value.len())
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_');
    if ok {
        Ok(Some(value.to_owned()))
    } else {
        Err(ApiError::BadRequest("install_id is not valid"))
    }
}

pub(super) fn token_response(tokens: &IssuedTokens) -> TokenResponse {
    TokenResponse {
        user_id: tokens.user_id.to_string(),
        access_token: tokens.access_token.clone(),
        refresh_token: Some(tokens.refresh_token.clone()),
        access_expires_at: tokens.access_expires_at,
    }
}

// --- Handlers ---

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
async fn register(
    _limited: RateLimited<PASSWORD>,
    State(state): State<AppState>,
    headers: HeaderMap,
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
    // Answered before hashing so a doomed request costs no Argon2id run. The
    // store re-checks both inside its transaction, which is what settles a
    // claim or a policy change racing this.
    if invite_code.is_none()
        && state.store.is_bootstrapped().await?
        && state.store.join_policy().await? == JoinPolicy::Invite
    {
        return Err(ApiError::BadRequest(INVITE_REQUIRED));
    }

    let hash = state.auth.hash_password(req.password).await?;
    let account = match state
        .store
        .register_account(
            &req.username,
            display_name,
            &hash,
            invite_code.as_deref(),
            state.voice.is_enabled(),
        )
        .await
    {
        Ok(account) => account,
        Err(RegisterError::UsernameTaken) => {
            return Err(ApiError::Conflict("username is already taken"));
        }
        // The deployment was claimed between the pre-check above and the
        // insert, so this registration needs a code after all.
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
        super::invites::announce_spent(&state, code).await;
    }
    state.hub.publish(Event::MemberJoined(account.id));
    super::welcome::post_welcome(&state, account.id).await;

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
    Ok(web_session::session_response(&headers, &tokens))
}

/// Creates a passwordless trial account; see [`trial::signup`].
async fn create_trial(
    _limited: RateLimited<PASSWORD>,
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<trial::TrialRequest>,
) -> Result<Response, ApiError> {
    trial::signup(state, headers, req).await
}

/// Gives a trial account a password; see [`trial::keep`].
async fn keep_trial(
    AuthedLimited(ctx): AuthedLimited<PASSWORD>,
    State(state): State<AppState>,
    Json(req): Json<trial::KeepRequest>,
) -> Result<Response, ApiError> {
    trial::keep(state, ctx.user_id, req).await
}

/// Says whether a live account, bot included, already holds this username.
///
/// Registration already answers 409 for a taken name, so this discloses nothing
/// new. It hashes nothing and writes nothing, so it charges the `INVITE_CHECK`
/// budget instead of spending the sign-in's `PASSWORD` one.
async fn check_username(
    _limited: RateLimited<INVITE_CHECK>,
    State(state): State<AppState>,
    Json(req): Json<UsernameCheckRequest>,
) -> Result<Json<UsernameCheckResponse>, ApiError> {
    validate_username(&req.username)?;
    let exists = state
        .store
        .live_user_id_by_username(&req.username)
        .await?
        .is_some();
    Ok(Json(UsernameCheckResponse { exists }))
}

/// A known install only meets its own source's delay, so strangers' guesses cannot keep the owner's device out.
async fn login_throttled(
    state: &AppState,
    user_id: UserId,
    source: &str,
    install_id: Option<&str>,
) -> Result<bool, ApiError> {
    if let Some(install_id) = install_id
        && state.store.is_known_install(user_id, install_id).await?
    {
        return Ok(state
            .store
            .login_throttled_own_source(user_id, source)
            .await?);
    }
    Ok(state.store.login_throttled(user_id, source).await?)
}

/// Verifies a password, and then either opens a session or asks for the second
/// factor.
///
/// The password check is unchanged and still runs first, including its decoy
/// hash for an unknown account: whether a second factor exists must not be
/// learnable without the password, or the challenge itself becomes a way to
/// enumerate which accounts have one.
async fn login(
    _limited: RateLimited<PASSWORD>,
    State(state): State<AppState>,
    parts: Parts,
    Json(req): Json<LoginRequest>,
) -> Result<LoginOutcome, ApiError> {
    validate_label(&req.device_name, "device_name must be 1 to 64 characters")?;
    let (client_kind, client_version) =
        parse_client_info(req.client_kind.as_deref(), req.client_version.as_deref())?;
    let install_id = parse_install_id(req.install_id.as_deref())?;
    // A credential that could never exist fails like a wrong one, so the error never teaches the policy.
    if validate_username(&req.username).is_err() || validate_password(&req.password).is_err() {
        state.auth.verify_decoy().await?;
        return Err(ApiError::bad_credentials());
    }

    let credentials = state.store.find_credentials(&req.username).await?;
    // Keyed like the limiter, so a stranger's guesses only throttle the stranger.
    let source = limit_key(&parts, None, &state.limiter);
    // A throttled account still runs the decoy and answers like a wrong password.
    let throttled = match &credentials {
        Some((user_id, _)) => {
            login_throttled(&state, *user_id, &source, install_id.as_deref()).await?
        }
        None => false,
    };
    let verified = match &credentials {
        Some((_, hash)) if !throttled => {
            state
                .auth
                .verify_password(req.password, hash.clone())
                .await?
        }
        // Spend a comparable amount of time so a missing account is not
        // distinguishable from a wrong password by response latency.
        _ => {
            state.auth.verify_decoy().await?;
            false
        }
    };

    let Some((user_id, _)) = credentials else {
        return Err(ApiError::bad_credentials());
    };
    if throttled {
        tracing::debug!(%user_id, "auth: sign-in refused, throttled");
        return Err(ApiError::bad_credentials());
    }
    if !verified {
        tracing::debug!(%user_id, "auth: sign-in refused, wrong password");
        state.store.record_login_failure(user_id, &source).await?;
        return Err(ApiError::bad_credentials());
    }
    state.store.clear_login_throttle(user_id, &source).await?;

    if state.store.totp_required_at_sign_in(user_id).await? {
        let challenge = state
            .store
            .begin_totp_challenge(
                user_id,
                &req.device_name,
                client_kind.as_deref(),
                client_version.as_deref(),
            )
            .await?;
        // No alert yet: `/auth/totp/verify` announces once the factor is met, so a stolen password alone cannot spam the account.
        return Ok(LoginOutcome::Challenge(super::totp::ChallengeResponse {
            totp_challenge: challenge.challenge,
            expires_at: challenge.expires_at,
        }));
    }

    let tokens = state
        .store
        .open_session_as(
            user_id,
            &req.device_name,
            client_kind.as_deref(),
            client_version.as_deref(),
            install_id.as_deref(),
        )
        .await?;
    tracing::debug!(user_id = %tokens.user_id, device_id = %tokens.device_id, client = ?client_kind, "auth: signed in");
    sessions_revoked(&state, tokens.user_id, &tokens.replaced);
    if tokens.returned {
        state.hub.publish(Event::MemberJoined(tokens.user_id));
        crate::discord::import::claim_waiting(&state, tokens.user_id).await;
    }
    super::sign_in_alert::announce(&state, &tokens, &req.device_name, client_kind.as_deref()).await;
    Ok(LoginOutcome::Tokens(web_session::session_response(
        &parts.headers,
        &tokens,
    )))
}

async fn refresh(
    _limited: RateLimited<REFRESH>,
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<refresh::RefreshRequest>,
) -> Result<Response, ApiError> {
    refresh::rotate(&state, &headers, req).await
}

async fn ws_ticket(
    Authed(ctx): Authed,
    parts: Parts,
    State(state): State<AppState>,
) -> Result<Json<TicketResponse>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Ticket)?;
    let (ticket, expires_at) = state.store.mint_ws_ticket(&ctx).await?;
    Ok(Json(TicketResponse { ticket, expires_at }))
}

async fn logout(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Response, ApiError> {
    state.store.revoke_session(ctx.session_id).await?;
    sessions_revoked(&state, ctx.user_id, &[ctx.session_id]);
    Ok(web_session::clearing(
        &headers,
        ctx.user_id,
        StatusCode::NO_CONTENT.into_response(),
    ))
}

/// Deletes the caller's own account: purge personal data, anonymize authored
/// content, tombstone the user, and revoke every session (closing live sockets).
async fn delete_account(
    AuthedLimited(ctx): AuthedLimited<PASSWORD>,
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<DeleteAccountRequest>,
) -> Result<Response, ApiError> {
    // A trial account has no password to confirm with; its session is its only credential.
    if !state.store.is_trial_account(ctx.user_id).await? {
        super::reauth::require_password(&state, ctx.user_id, req.password.as_deref()).await?;
    }
    super::reauth::require_current_code(&state, ctx.user_id, req.code.as_deref()).await?;
    let closed = match state
        .store
        .close_account_for_deletion(ctx.user_id, None)
        .await
    {
        Ok(closed) => closed,
        // A refusal is the caller's situation, not a server fault, so it must
        // not surface as a 500.
        Err(DeleteAccountError::WouldStrandDeployment) => {
            return Err(ApiError::Conflict(
                "you are the only administrator; appoint another before deleting your account",
            ));
        }
        Err(DeleteAccountError::UserNotFound) => return Err(ApiError::NotFound("no such account")),
        Err(DeleteAccountError::Internal(e)) => return Err(e.into()),
    };
    super::members::deleted_account::finish_closed_account(&state, ctx.user_id, closed).await;
    Ok(web_session::clearing(
        &headers,
        ctx.user_id,
        StatusCode::NO_CONTENT.into_response(),
    ))
}

pub(crate) use self::validation::{
    is_disallowed_label_char, validate_label, validate_password, validate_username,
};

mod refresh;
mod trial;
mod validation;
pub(super) mod web_session;

#[cfg(test)]
mod tests;
