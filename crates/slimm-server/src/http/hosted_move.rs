// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What whoever hosts this Space asks of it while a Discord server moves in with their bot. Not
//! for any client: the caller shows `SLIMM_MOVE_GATE_KEY`, which only the host and this server
//! have. Without that setting none of it is there.

use axum::Router;
use axum::extract::{DefaultBodyLimit, FromRequestParts, State};
use axum::http::StatusCode;
use axum::http::header::AUTHORIZATION;
use axum::http::request::Parts;
use axum::routing::{get, post};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use super::AppState;
use super::discord_imports::{ImportDto, snowflake};
use super::error::ApiError;
use super::extract::{Json, LIVEKIT_WEBHOOK, RateLimited};
use crate::discord::import::{HostedFiles, Wish};
use crate::ids::UserId;
use crate::store::{InviteTerms, now_ms};

const BODY_LIMIT: usize = 16 * 1024;
/// As long as an invite that the app makes for the same text.
const INVITE_LASTS_MS: i64 = 30 * 24 * 60 * 60 * 1000;
const NOBODY: &str = "nobody has an account in this Space yet";

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/hosted/move", get(show).post(copy).delete(cancel))
        .route("/hosted/move/pause", post(pause))
        .route("/hosted/move/invite", post(invite))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

/// The host itself. Charged by address first, like another caller without a session.
struct Host;

impl FromRequestParts<AppState> for Host {
    type Rejection = ApiError;

    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, ApiError> {
        RateLimited::<LIVEKIT_WEBHOOK>::from_request_parts(parts, state).await?;
        let key = state.discord_imports.gate_key();
        let key = key.ok_or(ApiError::NotFound("nobody hosts this server"))?;
        let shown = parts.headers.get(AUTHORIZATION);
        let shown = shown.and_then(|it| it.to_str().ok()?.strip_prefix("Bearer "));
        // Digests, so that the time it takes says nothing about how much of a guess was right.
        match shown.is_some_and(|it| Sha256::digest(it) == Sha256::digest(key)) {
            true => Ok(Self),
            false => Err(ApiError::Unauthorized),
        }
    }
}

#[derive(Serialize)]
struct HelperDto {
    name: String,
    role: String,
}

#[derive(Serialize)]
struct HostedMoveDto {
    /// Whether the owner has made their account, without which nothing is copied.
    claimed: bool,
    import: Option<ImportDto>,
    /// Who had power on Discord and is not here yet.
    helpers: Vec<HelperDto>,
    bots: Vec<String>,
    /// Bytes of files here, and how many there may be.
    file_bytes: i64,
    file_bytes_max: Option<u64>,
}

async fn owner(state: &AppState) -> Result<Option<UserId>, ApiError> {
    if !state.store.is_bootstrapped().await? {
        return Ok(None);
    }
    Ok(super::space_owner::settled_owner(state).await?)
}

async fn about(state: &AppState) -> Result<Json<HostedMoveDto>, ApiError> {
    let import = state.discord_imports.status(state).await?;
    let is_done = import.as_ref().is_some_and(|it| it.state == "done");
    let (helpers, bots) = match is_done {
        true => (
            state.store.helpers_to_invite().await?,
            state.store.bots_on_discord().await?,
        ),
        false => Default::default(),
    };
    let helpers = helpers.into_iter();
    Ok(Json(HostedMoveDto {
        claimed: owner(state).await?.is_some(),
        import: import.map(Into::into),
        helpers: helpers
            .map(|(name, role)| HelperDto { name, role })
            .collect(),
        bots,
        file_bytes: state.store.total_attachment_bytes().await?,
        file_bytes_max: state.media.max_total_attachment_bytes(),
    }))
}

async fn show(_: Host, State(state): State<AppState>) -> Result<Json<HostedMoveDto>, ApiError> {
    about(&state).await
}

#[derive(Deserialize)]
struct CopyBody {
    guild_id: String,
    guild_name: String,
    /// Who proved to the host that the server is theirs.
    owner_id: String,
    agreed_at: i64,
    space: String,
    files: HostedFiles,
}

async fn copy(
    _: Host,
    State(state): State<AppState>,
    Json(body): Json<CopyBody>,
) -> Result<Json<HostedMoveDto>, ApiError> {
    let by = owner(&state).await?.ok_or(ApiError::Conflict(NOBODY))?;
    let wish = Wish {
        guild: snowflake(&body.guild_id)?,
        name: body.guild_name,
        owner: snowflake(&body.owner_id)?,
        agreed_at_ms: body.agreed_at,
        space: body.space,
        files: body.files,
    };
    state.discord_imports.copy_hosted(&state, by, &wish).await?;
    about(&state).await
}

async fn pause(_: Host, State(state): State<AppState>) -> Result<Json<HostedMoveDto>, ApiError> {
    state.discord_imports.pause_hosted(&state).await?;
    about(&state).await
}

/// What is copied stays.
async fn cancel(_: Host, State(state): State<AppState>) -> Result<Json<HostedMoveDto>, ApiError> {
    state.discord_imports.cancel_hosted(&state).await?;
    about(&state).await
}

#[derive(Serialize)]
struct InviteDto {
    code: String,
}

/// An invite in the owner's name, for the text they paste on Discord.
async fn invite(
    _: Host,
    State(state): State<AppState>,
) -> Result<(StatusCode, Json<InviteDto>), ApiError> {
    let by = owner(&state).await?.ok_or(ApiError::Conflict(NOBODY))?;
    let terms = InviteTerms {
        expires_at: Some(now_ms() + INVITE_LASTS_MS),
        ..InviteTerms::default()
    };
    let made = state.store.create_invite_capped(by, terms, i64::MAX);
    let code = made.await?.ok_or(ApiError::Conflict(NOBODY))?.code;
    Ok((StatusCode::CREATED, Json(InviteDto { code })))
}
