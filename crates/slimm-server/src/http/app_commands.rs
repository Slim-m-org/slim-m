// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Commands bots registered through the Discord-compatible API, as a member meets them:
//! which there are, running one, and asking its bot for suggestions while typing.
//! See docs/discord-compat/design.md.

use std::sync::Arc;
use std::time::Duration;

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::routing::{get, post};
use serde::{Deserialize, Serialize};
use slimm_discord::command::{CHAT, Choice, CommandOption, MESSAGE, USER, check, suggested};
use slimm_discord::interaction::OptionValue;
use uuid::Uuid;

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, INTERACTION, Json};
use super::interactions::{InteractionDto, record_and_publish};
use super::messages::parse_uuid;
use super::participant::Participant;
use crate::hub::Event;
use crate::ids::{ChannelId, InteractionId, MessageId, UserId};
use crate::permissions::Permissions;
use crate::store::{Interaction, InteractionInput, InteractionKind, now_ms};

mod discovery;
mod offers;
mod typed;
mod values;

pub(super) use discovery::composer_hints;
use offers::{Offer, find, offered};
pub(super) use typed::typed;

/// A command's options are a few short values.
const BODY_LIMIT: usize = 64 * 1024;
/// How long a bot may take to suggest something, as on Discord.
const SUGGESTION_WAIT: Duration = Duration::from_secs(3);

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/channels/{channelId}/app-commands", get(list))
        .route(
            "/channels/{channelId}/app-commands/{commandId}/run",
            post(run),
        )
        .route(
            "/channels/{channelId}/app-commands/{commandId}/suggestions",
            post(suggest),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

/// One command on offer. `options` is as the bot registered it, in Discord's form.
#[derive(Serialize)]
struct AppCommandDto {
    id: Uuid,
    bot_user_id: Uuid,
    bot_display_name: String,
    /// `chat`, `user` or `message`: typed, or picked from the menu of a person or a message.
    kind: &'static str,
    name: String,
    description: String,
    options: Vec<CommandOption>,
    /// The bot has no session that would get the command, so running it is refused.
    offline: bool,
}

impl AppCommandDto {
    fn new(state: &AppState, offer: Offer) -> Self {
        let offline = !offer.is_heard(state);
        Self {
            id: offer.id,
            bot_user_id: offer.bot_id.0,
            bot_display_name: offer.bot_name,
            kind: match offer.command.kind {
                USER => "user",
                MESSAGE => "message",
                _ => "chat",
            },
            name: offer.command.name,
            description: offer.command.description,
            options: offer.command.options,
            offline,
        }
    }
}

/// Empty for a caller who cannot see the channel, so this is no oracle for whether it exists.
async fn list(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
) -> Result<Json<Vec<AppCommandDto>>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let offers = offered(&state, ctx.user_id, channel_id).await?;
    let shown = offers
        .into_iter()
        .map(|offer| AppCommandDto::new(&state, offer));
    Ok(Json(shown.collect()))
}

#[derive(Deserialize)]
struct RunRequest {
    /// Chosen by the client, so a retried run is the same run.
    id: String,
    /// Filled-in options in Discord's nested form; people, roles and channels by their own id.
    #[serde(default)]
    options: Vec<OptionValue>,
    /// The person or message a context menu command was used on.
    #[serde(default)]
    target_id: Option<String>,
    /// Whether this client can draw every kind of form field.
    #[serde(default)]
    rich_forms: bool,
}

/// Hands a command to its bot as one interaction, once however often it is sent.
async fn run(
    Participant(ctx): Participant<INTERACTION>,
    Path((channel_id, command_id)): Path<(String, String)>,
    State(state): State<AppState>,
    Json(req): Json<RunRequest>,
) -> Result<Json<InteractionDto>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let offer = find(&state, ctx.user_id, channel_id, parse_uuid(&command_id)?).await?;
    let id = InteractionId(parse_uuid(&req.id)?);
    let options = values::from_client(&state, (ctx.user_id, channel_id), req.options).await?;
    check(&offer.command, &options, false).map_err(refused)?;
    let mut run = offer.run(options);
    let target = req.target_id.as_deref().map(parse_uuid).transpose()?;
    match (offer.command.kind, target) {
        (CHAT, None) => {}
        (USER, Some(id)) if state.store.is_member(UserId(id)).await? => {
            run.target_user = Some(UserId(id));
        }
        (MESSAGE, Some(id)) => {
            let message = state.store.message(MessageId(id)).await?;
            let here = message.filter(|message| message.channel_id == channel_id);
            run.target_message = Some(here.ok_or(ApiError::NotFound("message not found"))?.id);
        }
        _ => return Err(ApiError::BadRequest("target_id does not fit this command")),
    }
    reachable(&state, &offer)?;
    let display_name = name_of(&state, ctx.user_id).await?;
    let place = (ctx.user_id, channel_id, id);
    let fresh = Interaction {
        rich_forms: req.rich_forms,
        ..interaction(&offer, place, InteractionKind::Command)
    };
    let input = InteractionInput {
        command: Some(run),
        ..InteractionInput::default()
    };
    record_and_publish(&state, fresh, display_name, input).await
}

fn refused(said: slimm_discord::command::Refused) -> ApiError {
    ApiError::BadRequestDetail(said.0)
}

pub(super) async fn name_of(state: &AppState, person: UserId) -> Result<String, ApiError> {
    let profile = state.store.user_profile(person).await?;
    Ok(profile.ok_or(ApiError::Forbidden)?.display_name)
}

/// A bot without a session never learns of a command, and the person has to be told.
fn reachable(state: &AppState, offer: &Offer) -> Result<(), ApiError> {
    if offer.is_heard(state) {
        return Ok(());
    }
    let (bot, command) = (&offer.bot_name, &offer.command.name);
    Err(ApiError::CommandRefused {
        status: StatusCode::CONFLICT,
        message: format!("{bot} is offline right now, so {command} was not run. Try again later."),
    })
}

fn interaction(
    offer: &Offer,
    (clicker_id, channel_id, id): (UserId, ChannelId, InteractionId),
    kind: InteractionKind,
) -> Interaction {
    Interaction {
        id,
        bot_id: offer.bot_id,
        clicker_id,
        channel_id,
        message_id: None,
        custom_id: offer.command.name.clone(),
        kind,
        option_id: None,
        created_at: now_ms(),
        wire_id: Uuid::now_v7(),
        answered: false,
        rich_forms: false,
        command_kind: Some(offer.command.kind),
    }
}

#[derive(Deserialize)]
struct SuggestRequest {
    /// The options so far; the one being typed has `focused` set.
    options: Vec<OptionValue>,
}

#[derive(Serialize)]
struct SuggestionsDto {
    choices: Vec<Choice>,
}

/// Asks the bot what could stand in the option being typed. No answer in time is an empty list.
async fn suggest(
    Participant(ctx): Participant<AUTHED_READ>,
    Path((channel_id, command_id)): Path<(String, String)>,
    State(state): State<AppState>,
    Json(req): Json<SuggestRequest>,
) -> Result<Json<SuggestionsDto>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let offer = find(&state, ctx.user_id, channel_id, parse_uuid(&command_id)?).await?;
    let options = values::from_client(&state, (ctx.user_id, channel_id), req.options).await?;
    check(&offer.command, &options, true).map_err(refused)?;
    let kind = open_question(&offer.command.options, &options).ok_or(ApiError::BadRequest(
        "no option with suggestions is focused",
    ))?;
    let id = InteractionId(Uuid::now_v7());
    let place = (ctx.user_id, channel_id, id);
    // Never stored, so the server's own id is the only one it has.
    let asked = Interaction {
        wire_id: id.0,
        ..interaction(&offer, place, InteractionKind::Autocomplete)
    };
    let mut question = state.hub.suggestions().ask(asked.clone());
    state.hub.publish(Event::InteractionCreated {
        interaction: Arc::new(asked),
        clicker_display_name: String::new(),
        input: Arc::new(InteractionInput {
            command: Some(offer.run(options)),
            ..InteractionInput::default()
        }),
    });
    let choices = tokio::time::timeout(SUGGESTION_WAIT, &mut question.answer).await;
    let choices = choices.ok().and_then(Result::ok).unwrap_or_default();
    Ok(Json(SuggestionsDto {
        choices: suggested(kind, choices),
    }))
}

/// The kind of the focused option, at whatever depth, if the bot makes suggestions for it.
fn open_question(wanted: &[CommandOption], given: &[OptionValue]) -> Option<u8> {
    given.iter().find_map(|one| {
        let spec = wanted.iter().find(|spec| spec.name == one.name)?;
        match one.options.as_deref() {
            Some(inner) => open_question(&spec.options, inner),
            None => (one.focused && spec.autocomplete).then_some(spec.kind),
        }
    })
}

/// Whether `person` may be offered anything in `channel_id` at all.
async fn may_use(
    state: &AppState,
    person: UserId,
    channel_id: ChannelId,
) -> anyhow::Result<Option<Permissions>> {
    let rights = state
        .store
        .permissions_in_channel(person, channel_id)
        .await?;
    let needed = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    let may = rights.contains(needed) && !state.store.is_bot(person).await?;
    Ok(may.then_some(rights))
}
