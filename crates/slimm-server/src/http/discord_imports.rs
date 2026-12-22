// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Copying a Discord server in, for administrators. The copying itself is
//! `crate::discord::import`; docs/discord-compat/import-screens.md says what a screen needs.
//!
//! The bot's token comes in once and never goes out again, not even in part.

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::routing::{delete, get, post, put};
use serde::{Deserialize, Serialize};
use slimm_discord::ids::Snowflake;

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, WRITE, require_base_permission};
use super::invite_page::request_origin;
use super::messages::parse_uuid;
use crate::discord::import::{self, Check, Choice, Options, Progress, Refusal, Report, Status};
use crate::ids::UserId;
use crate::permissions::Permissions;

/// Room for a list of a few thousand chosen channels.
const BODY_LIMIT: usize = 128 * 1024;
const TOKEN_MAX: usize = 200;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/discord-import", get(show).post(begin).delete(cancel))
        .route("/discord-import/code", post(renew_code))
        .route("/discord-import/channels", get(channels))
        .route("/discord-import/start", post(start))
        .route("/discord-import/pause", post(pause))
        .route("/discord-import/names", put(show_names))
        .route("/discord-import/people/{user_id}", delete(erase))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

impl From<Refusal> for ApiError {
    fn from(refusal: Refusal) -> Self {
        match refusal {
            Refusal::Conflict(why) => Self::Conflict(why),
            Refusal::Discord(why) => Self::ConflictDetail(why),
            Refusal::Internal(err) => err.into(),
        }
    }
}

#[derive(Serialize)]
struct OverviewDto {
    /// Whether people from Discord appear under their own names and pictures.
    names_shown: bool,
    /// The copy going on, or the last one.
    import: Option<ImportDto>,
}

#[derive(Serialize)]
struct ImportDto {
    id: String,
    /// waiting, ready, running, paused, done, cancelled or failed.
    state: &'static str,
    /// agreement, structure, people, history or finishing.
    phase: &'static str,
    bot_name: String,
    guild_id: Option<String>,
    guild_name: Option<String>,
    /// The address the owner is shown as the one that receives everything.
    space: String,
    code: Option<String>,
    code_seconds_left: Option<u64>,
    options: OptionsDto,
    problem: Option<String>,
    progress: Progress,
    report: Option<Report>,
    created_at: i64,
    finished_at: Option<i64>,
}

#[derive(Serialize, Deserialize)]
#[serde(default)]
struct OptionsDto {
    channels: Option<Vec<String>>,
    identity: bool,
    private_threads: bool,
    files: bool,
    avatars: bool,
    check: Check,
}

impl Default for OptionsDto {
    fn default() -> Self {
        Options::default().into()
    }
}

impl From<Options> for OptionsDto {
    fn from(options: Options) -> Self {
        Self {
            channels: options
                .channels
                .map(|ids| ids.iter().map(|id| id.0.to_string()).collect()),
            identity: options.identity,
            private_threads: options.private_threads,
            files: options.files,
            avatars: options.avatars,
            check: options.check,
        }
    }
}

impl TryFrom<OptionsDto> for Options {
    type Error = ApiError;

    fn try_from(dto: OptionsDto) -> Result<Self, ApiError> {
        let channels = dto
            .channels
            .map(|ids| ids.iter().map(|id| snowflake(id)).collect());
        Ok(Self {
            channels: channels.transpose()?,
            identity: dto.identity,
            private_threads: dto.private_threads,
            files: dto.files,
            avatars: dto.avatars,
            check: dto.check,
        })
    }
}

impl From<Status> for ImportDto {
    fn from(status: Status) -> Self {
        let (guild_id, guild_name) = status
            .guild
            .map(|(id, name)| (id.0.to_string(), name))
            .unzip();
        let (code, code_seconds_left) = status.code.unzip();
        Self {
            id: status.id.to_string(),
            state: status.state,
            phase: status.phase,
            bot_name: status.bot_name,
            guild_id,
            guild_name,
            space: status.space,
            code,
            code_seconds_left,
            options: status.options.into(),
            problem: status.problem,
            progress: status.progress,
            report: status.report,
            created_at: status.created_at,
            finished_at: status.finished_at,
        }
    }
}

#[derive(Serialize)]
struct ChannelDto {
    id: String,
    name: String,
    /// text, voice or forum.
    kind: &'static str,
    category: Option<String>,
    /// How many messages Discord counts; absent while it does not say.
    messages: Option<u64>,
}

impl From<Choice> for ChannelDto {
    fn from(choice: Choice) -> Self {
        Self {
            id: choice.id.0.to_string(),
            name: choice.name,
            kind: choice.kind,
            category: choice.category,
            messages: choice.messages,
        }
    }
}

fn snowflake(raw: &str) -> Result<Snowflake, ApiError> {
    Snowflake::parse(raw).ok_or(ApiError::BadRequest("that is not a Discord id"))
}

async fn require_admin(state: &AppState, user: UserId) -> Result<(), ApiError> {
    require_base_permission(state, user, Permissions::ADMINISTRATOR).await?;
    Ok(())
}

async fn show(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<OverviewDto>, ApiError> {
    require_admin(&state, ctx.user_id).await?;
    Ok(Json(OverviewDto {
        names_shown: state.discord_imports.names_shown(&state).await?,
        import: state.discord_imports.status(&state).await?.map(Into::into),
    }))
}

#[derive(Deserialize)]
struct BeginBody {
    token: String,
    /// Look at this server only, for a bot that is in several.
    guild_id: Option<String>,
}

async fn begin(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    parts: Parts,
    Json(body): Json<BeginBody>,
) -> Result<(StatusCode, Json<ImportDto>), ApiError> {
    require_admin(&state, ctx.user_id).await?;
    let token = body.token.trim();
    let is_plain = !token.is_empty()
        && token.len() <= TOKEN_MAX
        && token.bytes().all(|b| b.is_ascii_graphic());
    if !is_plain {
        return Err(ApiError::BadRequest("that is not a bot token"));
    }
    let guild = body.guild_id.as_deref().map(snowflake).transpose()?;
    // The owner agrees to an address, so without one there is nothing to agree to.
    let named = || {
        Some(format!(
            "{}://{}",
            parts.uri.scheme_str()?,
            parts.uri.authority()?
        ))
    };
    let space = request_origin(&parts)
        .or_else(named)
        .ok_or(ApiError::BadRequest(
            "the request does not name this Space's address",
        ))?;
    let status = state
        .discord_imports
        .begin(&state, ctx.user_id, token, (&space, guild))
        .await?;
    Ok((StatusCode::CREATED, Json(status.into())))
}

async fn renew_code(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
) -> Result<Json<ImportDto>, ApiError> {
    require_admin(&state, ctx.user_id).await?;
    Ok(Json(state.discord_imports.renew_code(&state).await?.into()))
}

async fn channels(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<Vec<ChannelDto>>, ApiError> {
    require_admin(&state, ctx.user_id).await?;
    let choices = state.discord_imports.choices(&state).await?;
    Ok(Json(choices.into_iter().map(Into::into).collect()))
}

#[derive(Deserialize)]
struct StartBody {
    /// Absent to go on where a paused copy stopped.
    options: Option<OptionsDto>,
}

async fn start(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    Json(body): Json<StartBody>,
) -> Result<Json<ImportDto>, ApiError> {
    require_admin(&state, ctx.user_id).await?;
    let options = body.options.map(Options::try_from).transpose()?;
    let status = state.discord_imports.start(&state, options).await?;
    Ok(Json(status.into()))
}

async fn pause(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
) -> Result<Json<ImportDto>, ApiError> {
    require_admin(&state, ctx.user_id).await?;
    Ok(Json(state.discord_imports.pause(&state).await?.into()))
}

async fn cancel(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
) -> Result<Json<ImportDto>, ApiError> {
    require_admin(&state, ctx.user_id).await?;
    Ok(Json(state.discord_imports.cancel(&state).await?.into()))
}

#[derive(Deserialize)]
struct NamesBody {
    shown: bool,
}

async fn show_names(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    Json(body): Json<NamesBody>,
) -> Result<StatusCode, ApiError> {
    require_admin(&state, ctx.user_id).await?;
    state.discord_imports.show_names(&state, body.shown).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Removes somebody from Discord and what they wrote, because they asked for it.
async fn erase(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    require_admin(&state, ctx.user_id).await?;
    if !import::erase(&state, UserId(parse_uuid(&user_id)?)).await? {
        return Err(ApiError::NotFound("nobody from Discord has that id"));
    }
    Ok(StatusCode::ACCEPTED)
}
