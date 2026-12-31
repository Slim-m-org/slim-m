// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Bot command registration routes: register, read one bot's set, and the
//! composer's channel-scoped discovery list. See
//! docs/decisions/0031-bot-command-registration.md.

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::routing::{get, put};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, WRITE};
use super::messages::parse_uuid;
use crate::arrange::Arrange as _;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::{BotCommand, BotCommandOption, SetBotCommandsError, VisibleBotCommand};

/// Lists newly added command names left out because another bot holds them.
const DROPPED_HEADER: &str = "x-slimm-dropped-commands";
const BODY_LIMIT: usize = 16 * 1024;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/bots/commands", put(set_commands))
        .route("/bots/{botId}/commands", get(get_commands))
        .route(
            "/channels/{channelId}/bot-commands",
            get(list_channel_commands),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Deserialize)]
struct BotCommandDto {
    name: String,
    description: String,
    #[serde(default)]
    usage: Option<String>,
    #[serde(default)]
    permission: Option<i64>,
    #[serde(default)]
    options: Vec<BotCommandOption>,
    #[serde(default = "listed")]
    dm: bool,
}

fn listed() -> bool {
    true
}

impl From<BotCommandDto> for BotCommand {
    fn from(dto: BotCommandDto) -> Self {
        Self {
            name: dto.name,
            description: dto.description,
            usage: dto.usage,
            permission: dto.permission,
            options: dto.options,
            dm: dto.dm,
        }
    }
}

#[derive(Deserialize)]
struct SetBotCommandsRequest {
    prefix: String,
    #[serde(default)]
    commands: Vec<BotCommandDto>,
    /// Where the bot answers; absent is everywhere it can view.
    #[serde(default)]
    channels: Option<Vec<String>>,
}

/// A bot's own registered set, unfiltered by any viewer's channel.
#[derive(Serialize)]
struct BotCommandRegistrationDto {
    /// Absent for a bot that has never registered anything.
    prefix: Option<String>,
    commands: Vec<RegisteredCommandDto>,
}

#[derive(Serialize)]
struct RegisteredCommandDto {
    name: String,
    description: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    usage: Option<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    options: Vec<BotCommandOption>,
}

/// Bulk-overwrites the caller's own registration; refused for a non-bot.
async fn set_commands(
    State(state): State<AppState>,
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Json(body): Json<SetBotCommandsRequest>,
) -> Result<Response, ApiError> {
    if !state.store.is_bot(ctx.user_id).await? {
        return Err(ApiError::Forbidden);
    }
    let commands: Vec<BotCommand> = body.commands.into_iter().map(BotCommand::from).collect();
    let channels = body
        .channels
        .map(|ids| {
            ids.iter()
                .map(|id| parse_uuid(id).map(ChannelId))
                .collect::<Result<Vec<_>, _>>()
        })
        .transpose()?;
    match state
        .store
        .set_bot_commands(ctx.user_id, &body.prefix, &commands, channels.as_deref())
        .await
    {
        Ok(dropped) if dropped.is_empty() => Ok(StatusCode::NO_CONTENT.into_response()),
        Ok(dropped) => {
            tracing::warn!(bot = %ctx.user_id, ?dropped, "bot command names already taken were not registered");
            Ok((
                StatusCode::NO_CONTENT,
                [(DROPPED_HEADER, dropped.join(","))],
            )
                .into_response())
        }
        Err(SetBotCommandsError::TooManyCommands) => Err(ApiError::BadRequest(
            "a bot may register at most 50 commands",
        )),
        Err(SetBotCommandsError::TooManyChannels) => {
            Err(ApiError::BadRequest("a bot may name at most 100 channels"))
        }
        Err(SetBotCommandsError::InvalidPrefix(msg) | SetBotCommandsError::InvalidCommand(msg)) => {
            Err(ApiError::BadRequest(msg))
        }
        Err(SetBotCommandsError::PrefixNotAssigned { assigned }) => Err(ApiError::ConflictDetail(
            format!("this bot is assigned the prefix {assigned}; register under it"),
        )),
        Err(SetBotCommandsError::Internal(err)) => Err(err.into()),
    }
}

/// A bot's whole registration; empty for one that never registered.
async fn get_commands(
    AuthedLimited(_ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
    Path(bot_id): Path<String>,
) -> Result<Json<BotCommandRegistrationDto>, ApiError> {
    let bot_id = UserId(parse_uuid(&bot_id)?);
    let registration = state.store.bot_commands(bot_id).await?;
    Ok(Json(match registration {
        Some(reg) => BotCommandRegistrationDto {
            prefix: Some(reg.prefix),
            commands: reg
                .commands
                .into_iter()
                .map(|c| RegisteredCommandDto {
                    name: c.name,
                    description: c.description,
                    usage: c.usage,
                    options: c.options,
                })
                .collect(),
        },
        None => BotCommandRegistrationDto {
            prefix: None,
            commands: Vec::new(),
        },
    }))
}

#[derive(Serialize)]
struct ChannelBotCommandDto {
    bot_user_id: String,
    bot_username: String,
    bot_display_name: String,
    prefix: String,
    name: String,
    description: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    usage: Option<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    options: Vec<BotCommandOption>,
    /// The bot has no live socket, so using the command gets no answer.
    offline: bool,
}

impl ChannelBotCommandDto {
    fn new(v: VisibleBotCommand, offline: bool) -> Self {
        Self {
            offline,
            bot_user_id: v.bot_user_id.to_string(),
            bot_username: v.bot_username,
            bot_display_name: v.bot_display_name,
            prefix: v.prefix,
            name: v.command.name,
            description: v.command.description,
            usage: v.command.usage,
            options: v.command.options,
        }
    }
}

/// The composer's discovery list; masked to empty for a caller lacking
/// VIEW_CHANNEL, the same rule `getChannelPermissions` uses.
async fn list_channel_commands(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
    Path(channel_id): Path<String>,
) -> Result<Json<Vec<ChannelBotCommandDto>>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let caller_permissions = state
        .store
        .permissions_in_channel(ctx.user_id, channel_id)
        .await?;
    if !caller_permissions.contains(Permissions::VIEW_CHANNEL) {
        return Ok(Json(Vec::new()));
    }
    let native = state
        .store
        .visible_bot_commands(channel_id, caller_permissions)
        .await?;
    let presence = state.hub.presence();
    let mut commands: Vec<(VisibleBotCommand, bool)> = native
        .into_iter()
        .map(|command| {
            let offline = !presence.is_connected(command.bot_user_id);
            (command, offline)
        })
        .collect();
    let known = commands.len();
    for (hint, offline) in
        super::app_commands::composer_hints(&state, ctx.user_id, channel_id).await?
    {
        let same = |(one, _): &(VisibleBotCommand, bool)| {
            one.prefix == hint.prefix && one.command.name.eq_ignore_ascii_case(&hint.command.name)
        };
        if !commands[..known].iter().any(same) {
            commands.push((hint, offline));
        }
    }
    let mut bot_ids: Vec<UserId> = commands.iter().map(|(c, _)| c.bot_user_id).collect();
    bot_ids.arrange();
    bot_ids.dedup();
    // A timed-out bot keeps its registration but shows it to nobody, as a removed one does.
    let timed_out = state.store.timed_out_among_until(&bot_ids).await?;
    Ok(Json(
        commands
            .into_iter()
            .filter(|(c, _)| !timed_out.contains_key(&c.bot_user_id))
            .map(|(command, offline)| ChannelBotCommandDto::new(command, offline))
            .collect(),
    ))
}
