// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Copying a Discord server in, for the owner of the Space. The copying itself is
//! `crate::discord::import`; docs/discord-compat/import-screens.md says what a screen needs.
//!
//! The bot's token comes in once and never goes out again, not even in part.

mod shapes;

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::routing::{delete, get, post, put};
use serde::Deserialize;
use slimm_discord_reader::ReadError;

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, WRITE, require_base_permission};
use super::invite_page::request_origin;
use super::messages::parse_uuid;
use super::space_owner::turn_for;
use crate::discord::import::{self, Imports, Options, Refusal};
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::SessionContext;
use shapes::{ChannelDto, CopiedDto, HeldBackDto, OptionsDto, OverviewDto};
pub(super) use shapes::{ImportDto, snowflake};

/// Room for a list of a few thousand chosen channels.
const BODY_LIMIT: usize = 128 * 1024;
const TOKEN_MAX: usize = 200;
const WRONG_TOKEN: &str = "Discord does not accept this bot token. On the Bot page press Reset Token, then Copy. The application id and the client secret do not work here";
const OWNER_ONLY: &str = "only the owner of this Space may do that";

pub fn routes() -> Router<AppState> {
    // Each changes something, and half of it would leave a bot signed in or a copy at work.
    let changes = Router::new()
        .route("/discord-import", post(begin).delete(cancel))
        .route("/discord-import/code", post(renew_code))
        .route("/discord-import/token", post(give_token))
        .route("/discord-import/start", post(start))
        .route("/discord-import/pause", post(pause))
        .route("/discord-import/removal", post(remove))
        .route("/discord-import/gone/{channel_id}", post(answer_gone))
        .route("/discord-import/names", put(show_names))
        .route("/discord-import/people/{user_id}", delete(erase));
    Router::new()
        .route("/discord-import", get(show))
        .route("/discord-import/channels", get(channels))
        .merge(changes)
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

impl From<Refusal> for ApiError {
    fn from(refusal: Refusal) -> Self {
        match refusal {
            Refusal::Conflict(why) => Self::Conflict(why),
            Refusal::NotOwner => Self::ForbiddenBecause(OWNER_ONLY),
            Refusal::Discord(why) => Self::ConflictDetail(why),
            Refusal::Read(ReadError::Token) => Self::ConflictDetail(WRONG_TOKEN.to_owned()),
            Refusal::Read(why) => Self::ConflictDetail(why.to_string()),
            Refusal::Host(refused) => super::discord_links::refused_by_host(refused),
            Refusal::Internal(err) => err.into(),
        }
    }
}

/// Moving a server is for whoever owns this Space, from looking at it to taking it out. What is
/// changed through the answer is judged once more in the write.
pub(super) async fn for_owner(
    state: &AppState,
    caller: &SessionContext,
) -> Result<Imports, ApiError> {
    if super::space_owner::settled_owner(state).await? != Some(caller.user_id) {
        return Err(ApiError::ForbiddenBecause(OWNER_ONLY));
    }
    Ok(state.discord_imports.asked_by_owner(caller.clone()))
}

async fn show(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<OverviewDto>, ApiError> {
    let imports = for_owner(&state, &ctx).await?;
    let held_back = state.store.held_back_discord_roles().await?;
    let gone = imports.gone(&state).await?;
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
        removal: imports.removal(&state).await?.map(Into::into),
        names_shown: imports.names_shown(&state).await?,
        import: imports.status(&state).await?.map(Into::into),
        host_move: imports.host_move().await,
        last_copy: imports.last_copy(&state).await?.map(Into::into),
        has_video_transcoder: state.video_transcoder.is_set(),
    }))
}

#[derive(Deserialize)]
struct BeginBody {
    token: String,
    /// Look at this server only, for a bot that is in several.
    guild_id: Option<String>,
}

/// A token as it can be sent on, whatever was pasted around it.
fn plain(token: &str) -> Result<&str, ApiError> {
    let token = token.trim();
    let is_plain = !token.is_empty()
        && token.len() <= TOKEN_MAX
        && token.bytes().all(|b| b.is_ascii_graphic());
    is_plain
        .then_some(token)
        .ok_or(ApiError::BadRequest("that is not a bot token"))
}

async fn begin(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    parts: Parts,
    Json(body): Json<BeginBody>,
) -> Result<(StatusCode, Json<ImportDto>), ApiError> {
    let imports = for_owner(&state, &ctx).await?;
    let token = plain(&body.token)?;
    let guild = body.guild_id.as_deref().map(snowflake).transpose()?;
    // The owner agrees to an address, so without one there is nothing to agree to.
    let named = || {
        Some(format!(
            "{}://{}",
            parts.uri.scheme_str()?,
            parts.uri.authority()?
        ))
    };
    let set = imports.address().map(str::to_owned);
    let space = set
        .or_else(|| request_origin(&parts))
        .or_else(named)
        .ok_or(ApiError::BadRequest(
            "the request does not name this Space's address",
        ))?;
    let status = imports
        .begin(&state, ctx.user_id, token, (&space, guild))
        .await?;
    Ok((StatusCode::CREATED, Json(status.into())))
}

async fn renew_code(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
) -> Result<Json<ImportDto>, ApiError> {
    let imports = for_owner(&state, &ctx).await?;
    Ok(Json(imports.renew_code(&state).await?.into()))
}

#[derive(Deserialize)]
struct TokenBody {
    token: String,
}

/// Another token of the same bot, once Discord refused the one that was here.
async fn give_token(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    Json(body): Json<TokenBody>,
) -> Result<Json<ImportDto>, ApiError> {
    let imports = for_owner(&state, &ctx).await?;
    let token = plain(&body.token)?;
    Ok(Json(imports.give_token(&state, token).await?.into()))
}

async fn channels(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<Vec<ChannelDto>>, ApiError> {
    let imports = for_owner(&state, &ctx).await?;
    let choices = imports.choices(&state).await?;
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
    let imports = for_owner(&state, &ctx).await?;
    let options = body.options.map(Options::try_from).transpose()?;
    let status = imports.start(&state, options).await?;
    Ok(Json(status.into()))
}

async fn pause(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
) -> Result<Json<ImportDto>, ApiError> {
    let imports = for_owner(&state, &ctx).await?;
    Ok(Json(imports.pause(&state).await?.into()))
}

async fn cancel(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
) -> Result<Json<ImportDto>, ApiError> {
    let imports = for_owner(&state, &ctx).await?;
    Ok(Json(imports.cancel(&state).await?.into()))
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
    let imports = for_owner(&state, &ctx).await?;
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
    let imports = for_owner(&state, &ctx).await?;
    let about = (ChannelId(parse_uuid(&channel_id)?), body.question);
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
    let imports = for_owner(&state, &ctx).await?;
    imports.show_names(&state, body.shown).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Removes somebody from Discord and what they wrote, because they asked for it.
async fn erase(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    require_base_permission(&state, ctx.user_id, Permissions::ADMINISTRATOR).await?;
    let person = UserId(parse_uuid(&user_id)?);
    // Made on first use, which is itself a write.
    state.store.discord_key().await?;
    let (judge, turn) = turn_for(&state, &ctx).await?;
    require_base_permission(&judge, ctx.user_id, Permissions::ADMINISTRATOR).await?;
    if !import::erase_in(&state, turn, person).await? {
        return Err(ApiError::NotFound("nobody from Discord has that id"));
    }
    Ok(StatusCode::ACCEPTED)
}
