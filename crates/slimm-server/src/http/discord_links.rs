// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The sync with a copied Discord server. The work is `crate::discord::link`.
//!
//! Whoever owns this Space begins one and decides what follows; every administrator sees it
//! and can hold or end it. Every member may know whether they can answer on Discord. The bot's
//! token comes in once and never goes out again.

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::routing::{delete, get, post, put};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, Query, WRITE, require_base_permission};
use super::invite_page::request_origin;
use super::messages::parse_uuid;
use super::space_owner::settled_owner;
use crate::discord::link::{AsideStatus, ChannelStatus, Held, Options, Status, StopRefusal, Way};
use crate::host_line::Refused;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::permissions::Permissions;

mod discord_link_host;

const BODY_LIMIT: usize = 4 * 1024;
const TOKEN_MAX: usize = 200;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/discord-link", get(show).post(begin).delete(stop))
        .route("/discord-link/code", post(renew_code))
        .route("/discord-link/options", put(choose))
        .route("/discord-link/start", post(start))
        .route("/discord-link/pause", post(pause))
        .route("/discord-link/deletes", post(let_go))
        .route("/discord-link/aside/{message_id}", delete(dismiss))
        .route("/discord-link/channels/{channel_id}", put(set_mode))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
        .merge(discord_link_host::routes())
}

#[derive(Serialize)]
struct OverviewDto {
    /// Whether the caller can answer on Discord: they linked an account that is a member there.
    can_reply: bool,
    /// The bot of whoever hosts this Space does it, or would.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    is_hosted: bool,
    /// The sync that goes on, or the last one; null for everybody who does not run this Space.
    link: Option<LinkDto>,
}

#[derive(Serialize)]
struct LinkDto {
    /// waiting, ready, running, paused or ended.
    state: &'static str,
    bot_name: String,
    guild_id: Option<String>,
    guild_name: Option<String>,
    space: String,
    space_confirmed: bool,
    code: Option<String>,
    code_seconds_left: Option<u64>,
    /// In place of the code where the bot is the one of whoever hosts this Space.
    #[serde(skip_serializing_if = "Option::is_none")]
    ask: Option<AskDto>,
    /// Where the bot is let into the Discord server, while the owner has not agreed.
    #[serde(skip_serializing_if = "Option::is_none")]
    invite_url: Option<String>,
    options: Options,
    problem: Option<String>,
    /// replies or in: what every channel does that has no choice of its own.
    mode: &'static str,
    live: bool,
    /// Channels and threads in which something of Discord is still to be read.
    catching_up: usize,
    /// False while Discord does not answer.
    reachable: bool,
    last_message_at: Option<i64>,
    waiting: i64,
    waiting_since: Option<i64>,
    looked_through: usize,
    to_look_through: usize,
    deletes_held_from_discord: bool,
    deletes_held_to_discord: bool,
    held_from_discord: i64,
    held_to_discord: i64,
    /// What `stop` asks about: held deletes and those that only wait.
    undone_from_discord: i64,
    undone_to_discord: i64,
    to_take_back: i64,
    kept_here: i64,
    /// Only the deletes that were held back still cross, and then it is over.
    ending: bool,
    left_out: i64,
    set_aside: i64,
    aside: Vec<AsideDto>,
    channels: Vec<ChannelDto>,
    created_at: i64,
    ended_at: Option<i64>,
}

/// The page on which the owner of the Discord server agrees.
#[derive(Serialize)]
struct AskDto {
    url: String,
    until: i64,
}

/// A message that did not get to Discord. The newest fifty are listed.
#[derive(Serialize)]
struct AsideDto {
    channel_id: String,
    message_id: String,
    reason: String,
    since: i64,
}

impl From<AsideStatus> for AsideDto {
    fn from(aside: AsideStatus) -> Self {
        Self {
            channel_id: aside.channel.to_string(),
            message_id: aside.message.to_string(),
            reason: aside.why,
            since: aside.since,
        }
    }
}

#[derive(Serialize)]
struct ChannelDto {
    channel_id: String,
    discord_id: Option<String>,
    /// replies, in or off.
    mode: &'static str,
    /// Why nothing comes from Discord or goes there at the moment.
    closed_in: Option<String>,
    closed_out: Option<String>,
    problem: Option<String>,
}

impl From<ChannelStatus> for ChannelDto {
    fn from(channel: ChannelStatus) -> Self {
        Self {
            channel_id: channel.id.to_string(),
            discord_id: channel.there.map(|id| id.0.to_string()),
            mode: channel.mode,
            closed_in: channel.closed_in,
            closed_out: channel.closed_out,
            problem: channel.problem,
        }
    }
}

impl From<Status> for LinkDto {
    fn from(status: Status) -> Self {
        let guild = status.guild.map(|(id, name)| (id.0.to_string(), name));
        let (guild_id, guild_name) = guild.unzip();
        let (code, code_seconds_left) = status.code.unzip();
        Self {
            state: status.state,
            bot_name: status.bot_name,
            guild_id,
            guild_name,
            space: status.space,
            space_confirmed: status.is_settled,
            code,
            code_seconds_left,
            ask: status.ask.map(|(url, until)| AskDto { url, until }),
            invite_url: status.invite,
            options: status.options,
            problem: status.problem,
            mode: status.mode,
            live: status.is_live,
            catching_up: status.catching_up,
            reachable: status.is_reachable,
            last_message_at: status.last_message_at,
            waiting: status.waiting,
            waiting_since: status.waiting_since,
            looked_through: status.looked_through,
            to_look_through: status.to_look_through,
            deletes_held_from_discord: status.is_held_in,
            deletes_held_to_discord: status.is_held_out,
            held_from_discord: status.held_in,
            held_to_discord: status.held_out,
            undone_from_discord: status.undone_in,
            undone_to_discord: status.undone_out,
            to_take_back: status.to_take_back,
            kept_here: status.kept_here,
            ending: status.is_ending,
            left_out: status.left_out,
            set_aside: status.set_aside,
            aside: status.aside.into_iter().map(Into::into).collect(),
            channels: status.channels.into_iter().map(Into::into).collect(),
            created_at: status.created_at,
            ended_at: status.ended_at,
        }
    }
}

async fn require_admin(state: &AppState, user: UserId) -> Result<(), ApiError> {
    require_base_permission(state, user, Permissions::ADMINISTRATOR).await?;
    Ok(())
}

async fn require_owner(state: &AppState, user: UserId) -> Result<(), ApiError> {
    if settled_owner(state).await? != Some(user) {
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
    let link = match require_admin(&state, ctx.user_id).await {
        Ok(()) => state.discord_links.status(&state).await?,
        Err(ApiError::Forbidden | ApiError::ForbiddenBecause(_)) => None,
        Err(err) => return Err(err),
    };
    Ok(Json(OverviewDto {
        can_reply: state.discord_links.can_reply(&state, ctx.user_id).await?,
        is_hosted: state.discord_links.is_hosted(&state).await?,
        link: link.map(Into::into),
    }))
}

#[derive(Deserialize)]
struct BeginBody {
    /// Left out where the bot of whoever hosts this Space does it.
    token: Option<String>,
}

/// What the host said about it, in the words clients know.
pub(super) fn refused_by_host(refused: Refused) -> ApiError {
    let code = refused.code();
    let message = match (&refused, code) {
        (Refused::Wait { seconds }, _) => {
            return ApiError::Later {
                status: StatusCode::TOO_MANY_REQUESTS,
                message: "the host was asked too often",
                code,
                retry_after_seconds: (*seconds).min(3600) as i64,
            };
        }
        (Refused::Away, _) => {
            return ApiError::Coded {
                status: StatusCode::SERVICE_UNAVAILABLE,
                message: "whoever hosts this Space does not answer",
                code,
            };
        }
        (_, "needs_owner" | "not_yours") => "only the owner of the Discord server can do that",
        (_, "taken") => "another Space already syncs with that Discord server",
        (_, "too_often") => "that was tried too often; try again later",
        (_, "discord_away") => "Discord does not answer; try again later",
        (_, "closed") => "whoever hosts this Space does not offer that any more",
        _ => "there is no Discord server here that the host's bot copied",
    };
    ApiError::Coded {
        status: StatusCode::CONFLICT,
        message,
        code,
    }
}

async fn begin_hosted(
    state: &AppState,
    user: UserId,
) -> Result<(StatusCode, Json<LinkDto>), ApiError> {
    let status = state.discord_links.ask_hosted(state, user).await?;
    Ok((StatusCode::CREATED, Json(status.into())))
}

async fn begin(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    parts: Parts,
    Json(body): Json<BeginBody>,
) -> Result<(StatusCode, Json<LinkDto>), ApiError> {
    require_owner(&state, ctx.user_id).await?;
    let links = &state.discord_links;
    if body.token.is_none() && links.is_hosted(&state).await? {
        return begin_hosted(&state, ctx.user_id).await;
    }
    let token = body.token.as_deref().unwrap_or_default().trim();
    let is_plain = !token.is_empty()
        && token.len() <= TOKEN_MAX
        && token.bytes().all(|b| b.is_ascii_graphic());
    if !is_plain {
        return Err(ApiError::BadRequest("that is not a bot token"));
    }
    // The owner agrees to an address, so without one there is nothing to agree to.
    let named = || {
        let uri = &parts.uri;
        Some(format!("{}://{}", uri.scheme_str()?, uri.authority()?))
    };
    let set = state.discord_imports.address().map(str::to_owned);
    let space = set.or_else(|| request_origin(&parts)).or_else(named);
    let space = space.ok_or(ApiError::BadRequest(
        "the request does not name this Space's address",
    ))?;
    let status = links.begin(&state, ctx.user_id, token, &space).await?;
    Ok((StatusCode::CREATED, Json(status.into())))
}

async fn renew_code(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
) -> Result<Json<LinkDto>, ApiError> {
    require_owner(&state, ctx.user_id).await?;
    let links = &state.discord_links;
    if links.is_hosted(&state).await? {
        return Ok(begin_hosted(&state, ctx.user_id).await?.1);
    }
    Ok(Json(links.renew_code(&state).await?.into()))
}

#[derive(Deserialize)]
struct ChooseBody {
    #[serde(flatten)]
    options: Options,
    /// For every channel that is not `off`, and for those that join later. Left out changes nothing.
    mode: Option<String>,
}

async fn choose(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    Json(body): Json<ChooseBody>,
) -> Result<Json<LinkDto>, ApiError> {
    require_owner(&state, ctx.user_id).await?;
    let mode = body.mode.as_deref();
    let links = &state.discord_links;
    if mode.is_some_and(|mode| !links.is_mode(mode)) {
        return Err(ApiError::BadRequest("mode must be replies or in"));
    }
    let status = links.choose(&state, (&body.options, mode)).await?;
    Ok(Json(status.into()))
}

async fn start(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
) -> Result<Json<LinkDto>, ApiError> {
    require_owner(&state, ctx.user_id).await?;
    let status = state.discord_links.start_as(&state, ctx.user_id).await?;
    Ok(Json(status.into()))
}

async fn pause(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
) -> Result<Json<LinkDto>, ApiError> {
    require_admin(&state, ctx.user_id).await?;
    Ok(Json(state.discord_links.pause_as(&state).await?.into()))
}

/// The `code` of the refusal below; the client's `ConflictException.heldDeletesCode`.
const HELD_CODE: &str = "held_deletes";

impl From<StopRefusal> for ApiError {
    fn from(refusal: StopRefusal) -> Self {
        match refusal {
            StopRefusal::Held {
                from_discord,
                to_discord,
            } => Self::ConflictCoded {
                message: format!(
                    "{} deletes are not carried out yet, {from_discord} from Discord and {to_discord} to Discord; choose whether to carry them out or drop them",
                    from_discord + to_discord
                ),
                code: HELD_CODE,
            },
            StopRefusal::Other(refusal) => refusal.into(),
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum HeldChoice {
    CarryOut,
    Drop,
}

#[derive(Deserialize)]
struct StopParams {
    /// What becomes of deletes that are not carried out yet; needed only when there are any.
    held: Option<HeldChoice>,
}

impl From<HeldChoice> for Held {
    fn from(held: HeldChoice) -> Self {
        match held {
            HeldChoice::CarryOut => Self::CarryOut,
            HeldChoice::Drop => Self::Drop,
        }
    }
}

async fn stop(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    Query(params): Query<StopParams>,
) -> Result<Json<LinkDto>, ApiError> {
    require_admin(&state, ctx.user_id).await?;
    let choice = params.held.map(Held::from);
    Ok(Json(state.discord_links.stop(&state, choice).await?.into()))
}

/// Gives up a message that did not get to Discord. A client sends this again when it got no
/// answer, so one that is not set aside is no mistake.
async fn dismiss(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(message_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    require_admin(&state, ctx.user_id).await?;
    let message = MessageId(parse_uuid(&message_id)?);
    state.discord_links.dismiss(&state, message).await?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum Origin {
    Discord,
    Space,
}

#[derive(Deserialize)]
struct LetGoBody {
    /// The side on which the many messages were deleted.
    from: Origin,
    /// `drop` forgets them, so that the messages stay. Left out they are carried out.
    held: Option<HeldChoice>,
}

/// Decides about deletes that were held back because there were suddenly many.
async fn let_go(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    Json(body): Json<LetGoBody>,
) -> Result<Json<LinkDto>, ApiError> {
    require_admin(&state, ctx.user_id).await?;
    let way = match body.from {
        Origin::Discord => Way::FromDiscord,
        Origin::Space => Way::ToDiscord,
    };
    let choice = body.held.map_or(Held::CarryOut, Held::from);
    let links = &state.discord_links;
    Ok(Json(links.let_go(&state, (way, choice)).await?.into()))
}

#[derive(Deserialize)]
struct ModeBody {
    mode: String,
}

async fn set_mode(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(body): Json<ModeBody>,
) -> Result<StatusCode, ApiError> {
    require_owner(&state, ctx.user_id).await?;
    let channel = ChannelId(parse_uuid(&channel_id)?);
    let links = &state.discord_links;
    if !links.is_mode(&body.mode) {
        return Err(ApiError::BadRequest("mode must be replies, in or off"));
    }
    if !links.set_mode(&state, channel, &body.mode).await? {
        return Err(ApiError::NotFound("that channel is not linked"));
    }
    Ok(StatusCode::NO_CONTENT)
}
