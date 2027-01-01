// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A member presses a bot's button, and the bot answers. Nothing about a press
//! is stored beyond one short-lived row. See
//! docs/decisions/0039-bot-message-buttons.md.

use std::sync::Arc;

use axum::Router;
use axum::extract::DefaultBodyLimit;
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::routing::post;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::AppState;
use super::ephemeral_anchor::Anchor;
use super::error::ApiError;
use super::extract::{Authed, INTERACTION, Json, enforce};
use super::form_choices::{Asking, Wanted};
use super::messages::message_layouts::controls_of;
use super::messages::parse_uuid;
use super::participant::Participant;
use crate::components::{self, INTERACTION_WINDOW_MS};
use crate::hub::{BotReply, Event};
use crate::ids::{ChannelId, InteractionId, MessageId, UserId};
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{DM_CHANNEL_KIND, Interaction, InteractionInput, InteractionKind, now_ms};

/// Every body here is a small JSON document; refused well before axum's 2 MB default.
const BODY_LIMIT: usize = 64 * 1024;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route(
            "/channels/{channelId}/messages/{messageId}/interactions",
            post(click),
        )
        .route(
            "/channels/{channelId}/interactions/{interactionId}/ack",
            post(ack),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Deserialize)]
struct ClickRequest {
    /// Chosen by the client, so a retried press is the same press.
    id: String,
    custom_id: String,
    /// The options chosen when `custom_id` names a select menu.
    #[serde(default)]
    values: Option<Vec<String>>,
}

#[derive(Serialize)]
pub(super) struct InteractionDto {
    id: String,
    created_at: i64,
}

/// A member presses a button on a bot's message. Any refusal that depends on
/// the message, the bot or the button is the same 404, so the route is not an
/// oracle for what a channel holds.
async fn click(
    Participant(ctx): Participant<INTERACTION>,
    Path((channel_id, message_id)): Path<(String, String)>,
    State(state): State<AppState>,
    Json(req): Json<ClickRequest>,
) -> Result<Json<InteractionDto>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let message_id = MessageId(parse_uuid(&message_id)?);
    let id = InteractionId(parse_uuid(&req.id)?);
    if !state
        .store
        .has_permission(ctx.user_id, channel_id, Permissions::VIEW_CHANNEL)
        .await?
        || state.store.is_bot(ctx.user_id).await?
    {
        return Err(ApiError::Forbidden);
    }
    let (bot_id, rows) = pressable(&state, ctx.user_id, channel_id, message_id).await?;
    require_live_bot(&state, bot_id, channel_id).await?;
    require_listening_bot(&state, bot_id, channel_id, (id, Some(message_id))).await?;
    let pressed = (req.custom_id.as_str(), req.values);
    let asking = Asking {
        state: &state,
        person: ctx.user_id,
        bot: bot_id,
        channel: channel_id,
    };
    let (kind, input) = press_input(&asking, &rows, pressed).await?;
    let display_name = state
        .store
        .user_profile(ctx.user_id)
        .await?
        .ok_or(ApiError::Forbidden)?
        .display_name;
    let fresh = Interaction {
        id,
        bot_id,
        clicker_id: ctx.user_id,
        channel_id,
        message_id: Some(message_id),
        custom_id: req.custom_id,
        kind,
        option_id: None,
        created_at: now_ms(),
        wire_id: Uuid::now_v7(),
        answered: false,
        command_kind: None,
    };
    record_and_publish(&state, fresh, display_name, input).await
}

/// Whose controls `message_id` carries, and which: a channel's message, or one only `person` sees.
async fn pressable(
    state: &AppState,
    person: UserId,
    channel_id: ChannelId,
    message_id: MessageId,
) -> Result<(UserId, Vec<components::ComponentRow>), ApiError> {
    const GONE: ApiError = ApiError::NotFound("message not found");
    let Some(message) = state.store.message(message_id).await? else {
        let held = state.hub.private_messages();
        let controls = held.controls_for((channel_id, message_id), person);
        return controls.ok_or(GONE);
    };
    if message.channel_id != channel_id {
        return Err(GONE);
    }
    let rows = controls_of(state, message_id).await?;
    Ok((message.author_id.ok_or(GONE)?, rows))
}

/// The bot must still be a bot that can see the channel and hold a live token,
/// or its buttons and forms no longer work.
pub(super) async fn require_live_bot(
    state: &AppState,
    bot_id: UserId,
    channel_id: ChannelId,
) -> Result<(), ApiError> {
    let hears = state.store.is_bot(bot_id).await?
        && state
            .store
            .has_permission(bot_id, channel_id, Permissions::VIEW_CHANNEL)
            .await?;
    if !hears {
        return Err(ApiError::NotFound("message not found"));
    }
    if !state.store.bot_has_live_token(bot_id).await? {
        return Err(ApiError::NotFound(
            "that bot has been removed, so its buttons no longer work",
        ));
    }
    Ok(())
}

/// A bot written for Discord that has no session here never learns of a press or a form, so
/// either is refused before anything is used up. A bot with a socket of ours open takes them,
/// whatever it was before; a Discord session opens none.
pub(super) async fn require_listening_bot(
    state: &AppState,
    bot_id: UserId,
    channel_id: ChannelId,
    (id, message_id): (InteractionId, Option<MessageId>),
) -> Result<(), ApiError> {
    let channel = state.store.channel(channel_id).await?;
    let is_private = channel.is_some_and(|c| c.kind == DM_CHANNEL_KIND);
    if state.hub.listening_bots().hears(bot_id, is_private)
        || state.hub.presence().has_socket(bot_id)
        || !state.store.speaks_discord(bot_id, message_id).await?
        // A retry of one that arrived is answered as it was.
        || state.store.interaction(id).await?.is_some()
    {
        return Ok(());
    }
    Err(ApiError::Coded {
        status: StatusCode::CONFLICT,
        message: "that bot is offline right now",
        code: "bot_away",
    })
}

/// What the press is: a button, or a choice from a menu that must be a legal one.
async fn press_input(
    asking: &Asking<'_>,
    rows: &[components::ComponentRow],
    (custom_id, values): (&str, Option<Vec<String>>),
) -> Result<(InteractionKind, InteractionInput), ApiError> {
    if components::clickable(rows, custom_id).is_some() {
        return match values {
            None => Ok((InteractionKind::Button, InteractionInput::default())),
            Some(_) => Err(ApiError::BadRequest("a button takes no values")),
        };
    }
    let select =
        components::selectable(rows, custom_id).ok_or(ApiError::NotFound("message not found"))?;
    let values = values.ok_or(ApiError::BadRequest("a select needs values"))?;
    const NOT_OFFERED: ApiError =
        ApiError::BadRequest("the values are not a choice this menu offers");
    let values = match select.picks {
        Some(_) if !select.takes(values.len()) => return Err(NOT_OFFERED),
        Some(kind) => {
            let channel_kinds = &select.channel_kinds;
            let wanted = Wanted {
                kind,
                channel_kinds,
            };
            asking.picked_in_menu(wanted, &values).await?
        }
        None if !select.accepts(&values) => return Err(NOT_OFFERED),
        None => values,
    };
    Ok((
        InteractionKind::Select,
        InteractionInput {
            values,
            ..InteractionInput::default()
        },
    ))
}

/// Stores a fresh click and hands it to the bot, once. A press id is its own
/// id space: one that names a message could otherwise be aimed at that
/// message's author.
pub(super) async fn record_and_publish(
    state: &AppState,
    fresh: Interaction,
    clicker_display_name: String,
    input: InteractionInput,
) -> Result<Json<InteractionDto>, ApiError> {
    if state
        .store
        .message_including_deleted(MessageId(fresh.id.0))
        .await?
        .is_some()
    {
        return Err(ApiError::Conflict("interaction id already used"));
    }
    let (stored, is_new) = state
        .store
        .record_interaction(&fresh)
        .await?
        .ok_or(ApiError::Conflict("interaction id already used"))?;
    let dto = InteractionDto {
        id: stored.id.to_string(),
        created_at: stored.created_at,
    };
    if is_new {
        state.hub.publish(Event::InteractionCreated {
            interaction: Arc::new(stored),
            clicker_display_name,
            input: Arc::new(input),
        });
    }
    Ok(Json(dto))
}

/// The bot says it has seen the press and needs no visible answer, so the
/// clicker's button stops waiting.
async fn ack(
    Authed(ctx): Authed,
    Path((channel_id, interaction_id)): Path<(String, String)>,
    parts: Parts,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let id = InteractionId(parse_uuid(&interaction_id)?);
    answer_from_bot(&state, ctx.user_id, channel_id, id).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Marks a click answered on behalf of `bot_id` and tells the clicker, once.
/// Only the bot the click was addressed to may answer it.
pub(super) async fn answer_from_bot(
    state: &AppState,
    bot_id: UserId,
    channel_id: ChannelId,
    id: InteractionId,
) -> Result<Interaction, ApiError> {
    let interaction = own_interaction(state, bot_id, channel_id, id).await?;
    answer(state, &interaction).await?;
    Ok(interaction)
}

/// Tells the clicker their press was answered, the first time only.
pub(super) async fn answer(state: &AppState, interaction: &Interaction) -> Result<(), ApiError> {
    if state
        .store
        .mark_interaction_answered(interaction.id)
        .await?
    {
        state
            .hub
            .publish(Event::BotReply(BotReply::InteractionAnswered {
                interaction: Arc::new(interaction.clone()),
            }));
    }
    Ok(())
}

/// The click `id` if it is still open, in `channel_id`, and addressed to `bot_id`.
pub(super) async fn own_interaction(
    state: &AppState,
    bot_id: UserId,
    channel_id: ChannelId,
    id: InteractionId,
) -> Result<Interaction, ApiError> {
    state
        .store
        .interaction(id)
        .await?
        .filter(|i| i.bot_id == bot_id && i.channel_id == channel_id)
        .ok_or(ApiError::NotFound("interaction not found"))
}

/// A press as a private-reply anchor: the recipient is whoever pressed. Only
/// the bot the press went to can use it, and it never reads as a message id.
/// The per-anchor budget and the window are the same as a message anchor's.
pub(super) async fn resolve_press(
    state: &AppState,
    bot_id: UserId,
    channel_id: ChannelId,
    id: InteractionId,
) -> Result<Anchor, ApiError> {
    let interaction = own_interaction(state, bot_id, channel_id, id).await?;
    Ok(Anchor {
        id: id.0,
        recipient_id: interaction.clicker_id,
        in_reply_to_id: MessageId(id.0),
        expires_at: interaction.created_at + INTERACTION_WINDOW_MS,
        press: Some(id),
    })
}
