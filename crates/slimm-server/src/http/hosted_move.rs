// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What whoever hosts this Space asks of it while a Discord server moves in with their bot. Not
//! for any client: the caller shows the key of the host (see [`super::host_key`]). On a server
//! that nobody hosts none of it is there.

use axum::Router;
use axum::extract::{DefaultBodyLimit, State};
use axum::http::StatusCode;
use axum::routing::{get, post};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::discord_imports::{ImportDto, snowflake};
use super::error::ApiError;
use super::extract::Json;
use super::host_key::Host;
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
    /// Accounts ever made besides the owner's; those who left count, bots and copied people do not.
    others_ever: i64,
    /// Whether anybody but the copy and the server itself ever wrote something.
    is_written_in: bool,
    /// Bytes of files here, and how many there may be.
    file_bytes: i64,
    file_bytes_max: Option<u64>,
    /// Always true: a server that does not know the choice says nothing, and it is not offered.
    can_optimize_files: bool,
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
    // The names of a server that did not come with the host's bot are none of the host's.
    let import = import.map(|mut import| {
        if !import.is_hosted {
            import.progress = import.progress.without_names();
        }
        import
    });
    let helpers = helpers.into_iter();
    Ok(Json(HostedMoveDto {
        claimed: owner(state).await?.is_some(),
        import: import.map(Into::into),
        helpers: helpers
            .map(|(name, role)| HelperDto { name, role })
            .collect(),
        bots,
        others_ever: state.store.others_ever().await?,
        is_written_in: state.store.is_written_in().await?,
        file_bytes: state.store.total_attachment_bytes().await?,
        file_bytes_max: state.media.max_total_attachment_bytes(),
        can_optimize_files: true,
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
    #[serde(default)]
    optimize_files: bool,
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
        optimize_files: body.optimize_files,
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
