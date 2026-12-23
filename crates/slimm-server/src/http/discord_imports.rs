// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Copying a Discord server in, for the owner of the Space. The copying itself is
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
use crate::discord::import::{
    self, Check, Choice, Gone, Options, Progress, Refusal, Removal, Removed, Report, Status,
};
use crate::ids::{ChannelId, UserId};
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
        .route("/discord-import/removal", post(remove))
        .route("/discord-import/gone/{channel_id}", post(answer_gone))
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
    /// Members whose roles from Discord have power over others, which an administrator gives.
    held_back: Vec<HeldBackDto>,
    /// Taking a copy out again: the one going on, or the last one.
    removal: Option<RemovalDto>,
    /// Channels Discord has nothing of any more, for the owner to decide about.
    gone: Vec<GoneDto>,
    /// The server that a removal takes out, whose name it asks for.
    copied: Option<CopiedDto>,
}

#[derive(Serialize)]
struct CopiedDto {
    guild_id: String,
    guild_name: String,
    /// People without an account here are left, whom `names_shown` is about.
    has_people: bool,
}

impl CopiedDto {
    /// The last server of which something is here, whatever became of a newer import.
    async fn find(state: &AppState) -> anyhow::Result<Option<Self>> {
        let Some((id, guild_name)) = state.store.copied_discord_server().await? else {
            return Ok(None);
        };
        Ok(Some(Self {
            guild_id: (id as u64).to_string(),
            guild_name,
            has_people: state.store.has_imported_people().await?,
        }))
    }
}

#[derive(Serialize)]
struct GoneDto {
    channel_id: String,
    /// Goes back with the answer.
    question: i64,
    name: String,
    /// Deleted on Discord, and not only empty there.
    is_deleted: bool,
    messages: i64,
    /// It was decided that they go, and that is going on.
    is_deleting: bool,
}

impl From<Gone> for GoneDto {
    fn from(gone: Gone) -> Self {
        Self {
            channel_id: gone.channel.to_string(),
            question: gone.question,
            name: gone.name,
            is_deleted: gone.is_deleted,
            messages: gone.messages,
            is_deleting: gone.is_going,
        }
    }
}

#[derive(Serialize)]
struct RemovalDto {
    guild_name: String,
    started_at: i64,
    finished_at: Option<i64>,
    /// What is gone so far, and what stays because members use it.
    #[serde(flatten)]
    done: Removed,
}

impl From<Removal> for RemovalDto {
    fn from(removal: Removal) -> Self {
        Self {
            guild_name: removal.guild_name,
            started_at: removal.started_at,
            finished_at: removal.finished_at,
            done: removal.done,
        }
    }
}

#[derive(Serialize)]
struct HeldBackDto {
    user_id: String,
    role_ids: Vec<String>,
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
    /// Whether whoever runs the server has set that address, not just the request that began it.
    space_confirmed: bool,
    code: Option<String>,
    code_seconds_left: Option<u64>,
    options: OptionsDto,
    problem: Option<String>,
    progress: Progress,
    /// How many private threads of the server fit, with those that are here already.
    private_threads_fit: i64,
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
    everyone_rights: bool,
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
            everyone_rights: options.everyone_rights,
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
            everyone_rights: dto.everyone_rights,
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
            space_confirmed: status.is_settled,
            code,
            code_seconds_left,
            options: status.options.into(),
            problem: status.problem,
            private_threads_fit: status.private_places,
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
    /// Absent when Discord took too long, and for channels that have none.
    private_threads: Option<u64>,
    /// Somebody sees it on Discord but not its history, and will not see the copy.
    history_hidden: bool,
}

impl From<Choice> for ChannelDto {
    fn from(choice: Choice) -> Self {
        Self {
            id: choice.id.0.to_string(),
            name: choice.name,
            kind: choice.kind,
            category: choice.category,
            messages: choice.messages,
            private_threads: choice.private_threads,
            history_hidden: choice.hides_history,
        }
    }
}

fn snowflake(raw: &str) -> Result<Snowflake, ApiError> {
    Snowflake::parse(raw).ok_or(ApiError::BadRequest("that is not a Discord id"))
}

/// Moving a server is for whoever owns this Space, from looking at it to taking it out.
async fn require_owner(state: &AppState, user: UserId) -> Result<(), ApiError> {
    if super::space_owner::settled_owner(state).await? != Some(user) {
        return Err(ApiError::ForbiddenBecause(
            "only the owner of this Space may do that",
        ));
    }
    Ok(())
}

async fn show(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<OverviewDto>, ApiError> {
    require_owner(&state, ctx.user_id).await?;
    let held_back = state.store.held_back_discord_roles().await?;
    let gone = state.discord_imports.gone(&state).await?;
    Ok(Json(OverviewDto {
        copied: CopiedDto::find(&state).await?,
        gone: gone.into_iter().map(Into::into).collect(),
        held_back: held_back
            .into_iter()
            .map(|(user, roles)| HeldBackDto {
                user_id: user.to_string(),
                role_ids: roles.iter().map(ToString::to_string).collect(),
            })
            .collect(),
        removal: state.discord_imports.removal(&state).await?.map(Into::into),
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
    require_owner(&state, ctx.user_id).await?;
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
    let set = state.discord_imports.address().map(str::to_owned);
    let space = set
        .or_else(|| request_origin(&parts))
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
    require_owner(&state, ctx.user_id).await?;
    Ok(Json(state.discord_imports.renew_code(&state).await?.into()))
}

async fn channels(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<Vec<ChannelDto>>, ApiError> {
    require_owner(&state, ctx.user_id).await?;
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
    require_owner(&state, ctx.user_id).await?;
    let options = body.options.map(Options::try_from).transpose()?;
    let status = state.discord_imports.start(&state, options).await?;
    Ok(Json(status.into()))
}

async fn pause(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
) -> Result<Json<ImportDto>, ApiError> {
    require_owner(&state, ctx.user_id).await?;
    Ok(Json(state.discord_imports.pause(&state).await?.into()))
}

async fn cancel(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
) -> Result<Json<ImportDto>, ApiError> {
    require_owner(&state, ctx.user_id).await?;
    Ok(Json(state.discord_imports.cancel(&state).await?.into()))
}

#[derive(Deserialize)]
struct RemovalBody {
    /// The name of the copied server, typed by whoever wants it gone.
    guild_name: String,
}

/// Takes the last copied server out again, in the background.
async fn remove(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    Json(body): Json<RemovalBody>,
) -> Result<StatusCode, ApiError> {
    require_owner(&state, ctx.user_id).await?;
    let imports = &state.discord_imports;
    imports
        .remove(&state, ctx.user_id, &body.guild_name)
        .await?;
    Ok(StatusCode::ACCEPTED)
}

#[derive(Deserialize)]
struct GoneBody {
    /// The one that was on the screen; by now there may be another.
    question: i64,
    /// Delete what was copied from there, or keep it for good.
    delete: bool,
}

/// Decides about a channel that Discord has nothing of any more.
async fn answer_gone(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(body): Json<GoneBody>,
) -> Result<StatusCode, ApiError> {
    require_owner(&state, ctx.user_id).await?;
    let about = (ChannelId(parse_uuid(&channel_id)?), body.question);
    let imports = &state.discord_imports;
    imports.answer_gone(&state, about, body.delete).await?;
    Ok(StatusCode::ACCEPTED)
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
    require_owner(&state, ctx.user_id).await?;
    state.discord_imports.show_names(&state, body.shown).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Removes somebody from Discord and what they wrote, because they asked for it.
async fn erase(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    require_base_permission(&state, ctx.user_id, Permissions::ADMINISTRATOR).await?;
    if !import::erase(&state, UserId(parse_uuid(&user_id)?)).await? {
        return Err(ApiError::NotFound("nobody from Discord has that id"));
    }
    Ok(StatusCode::ACCEPTED)
}
