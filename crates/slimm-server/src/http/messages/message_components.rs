// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Buttons on a bot's own message: the send-path helpers and the route a bot
//! uses to replace or clear them. See docs/decisions/0039-bot-message-buttons.md.

use std::sync::Arc;

use axum::Router;
use axum::extract::DefaultBodyLimit;
use axum::extract::{Path, State};
use axum::routing::put;
use serde::{Deserialize, Serialize};

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{AuthedLimited, Json, WRITE};
use super::super::interactions::{answer, own_interaction};
use super::super::module_hooks::{Draft, Field, HookPoint, guard_write};
use super::super::picked::{self, Readers};
use super::parse_uuid;
use crate::components::{self, ComponentRow};
use crate::hub::{Event, MessageEvent};
use crate::ids::{ChannelId, InteractionId, MessageId, UserId};
use crate::permissions::Permissions;

/// Every body here is a small JSON document; refused well before axum's 2 MB default.
const BODY_LIMIT: usize = 64 * 1024;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route(
            "/channels/{channelId}/messages/{messageId}/components",
            put(set_components),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

/// `raw` checked against the caps. Only a bot may attach buttons, and saying
/// so beats dropping them silently: the caller is a program that would
/// otherwise never learn its buttons were discarded.
pub(in crate::http) async fn honored_for_send(
    state: &AppState,
    caller: UserId,
    raw: Vec<ComponentRow>,
    readers: Readers,
) -> Result<Vec<ComponentRow>, ApiError> {
    if raw.is_empty() {
        return Ok(raw);
    }
    if !state.store.is_bot(caller).await? {
        return Err(ApiError::Forbidden);
    }
    checked(state, caller, raw, readers).await
}

async fn checked(
    state: &AppState,
    bot: UserId,
    raw: Vec<ComponentRow>,
    readers: Readers,
) -> Result<Vec<ComponentRow>, ApiError> {
    let mut rows = components::validate(raw, super::super::hidden_chars::is_hidden_char)
        .map_err(ApiError::BadRequest)?;
    let menus = rows.iter_mut().filter_map(|row| row.select.as_mut());
    picked::fill(&state.store, bot, readers, menus).await?;
    Ok(rows)
}

/// Every label and placeholder on `rows`, for the interceptor chain to read and rewrite.
pub(in crate::http) fn label_fields(rows: &mut [ComponentRow]) -> Vec<Field<'_>> {
    use crate::components::select::{MAX_DESCRIPTION_CHARS, MAX_PLACEHOLDER_CHARS};
    let mut fields = Vec::new();
    for row in rows {
        for button in &mut row.buttons {
            fields.push(Field::new(&mut button.label, components::MAX_LABEL_CHARS));
        }
        let Some(select) = &mut row.select else {
            continue;
        };
        if let Some(placeholder) = &mut select.placeholder {
            fields.push(Field::new(placeholder, MAX_PLACEHOLDER_CHARS));
        }
        // The names in such a menu are the Space's own, and not the bot's words.
        if select.picks.is_some() {
            continue;
        }
        for option in &mut select.options {
            fields.push(Field::new(&mut option.label, components::MAX_LABEL_CHARS));
            if let Some(description) = &mut option.description {
                fields.push(Field::new(description, MAX_DESCRIPTION_CHARS));
            }
        }
    }
    fields
}

/// Stores `rows` on a fresh send, or on a retry whose first attempt stored
/// none, then reads back what the message really has.
pub(in crate::http) async fn store_and_reload(
    state: &AppState,
    message_id: MessageId,
    fresh: bool,
    rows: &[ComponentRow],
) -> anyhow::Result<Vec<ComponentRow>> {
    // A retry stores what its first attempt failed to; one that already has buttons leaves them, edits included.
    if !rows.is_empty()
        && (fresh
            || state
                .store
                .components_for_message(message_id)
                .await?
                .is_empty())
    {
        state.store.set_message_components(message_id, rows).await?;
    }
    state.store.components_for_message(message_id).await
}

#[derive(Deserialize)]
struct SetComponentsRequest {
    /// The whole new list; empty clears every button.
    components: Vec<ComponentRow>,
    /// The click this change answers, if any.
    #[serde(default)]
    interaction_id: Option<String>,
}

#[derive(Serialize)]
struct ComponentsDto {
    components: Vec<ComponentRow>,
}

/// A bot replaces the buttons on a message it authored, for example to disable
/// them once a choice is made. Every viewer is told over the socket.
async fn set_components(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path((channel_id, message_id)): Path<(String, String)>,
    State(state): State<AppState>,
    Json(req): Json<SetComponentsRequest>,
) -> Result<Json<ComponentsDto>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let message_id = MessageId(parse_uuid(&message_id)?);
    let interaction_id = req
        .interaction_id
        .as_deref()
        .map(|raw| parse_uuid(raw).map(InteractionId))
        .transpose()?;
    let mut rows = checked(&state, ctx.user_id, req.components, Readers::All).await?;
    let needed = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    if !state.store.is_bot(ctx.user_id).await?
        || !state
            .store
            .has_permission(ctx.user_id, channel_id, needed)
            .await?
    {
        return Err(ApiError::Forbidden);
    }
    let message = state
        .store
        .message(message_id)
        .await?
        .filter(|m| m.channel_id == channel_id)
        .ok_or(ApiError::NotFound("message not found"))?;
    if message.author_id != Some(ctx.user_id) {
        return Err(ApiError::Forbidden);
    }
    if state.store.layout_of_message(message_id).await?.is_some() {
        return Err(ApiError::BadRequest(
            "this message is a layout, so edit it with a new layout",
        ));
    }
    // Checked before anything changes: a bad press id must not leave the buttons half-updated.
    let press = match interaction_id {
        Some(id) => Some(own_interaction(&state, ctx.user_id, channel_id, id).await?),
        None => None,
    };
    if press
        .as_ref()
        .is_some_and(|p| p.message_id != Some(message_id))
    {
        return Err(ApiError::NotFound("interaction not found"));
    }
    let draft = Draft {
        point: HookPoint::PreEdit,
        channel_id,
        actor: ctx.user_id,
        reply_to: message.reply_to_id,
        content: None,
        carries_more: true,
        own_module: None,
    };
    let still_may = super::super::write_refusal::require(&state, ctx.user_id, channel_id, needed);
    guard_write(&state, &draft, &mut label_fields(&mut rows), still_may).await?;
    state
        .store
        .set_message_components(message_id, &rows)
        .await?;
    state
        .hub
        .publish(Event::Message(MessageEvent::ComponentsChanged {
            channel_id,
            message_id,
            components: Arc::new(rows.clone()),
            layout: None,
        }));
    if let Some(press) = &press {
        answer(&state, press).await?;
    }
    Ok(Json(ComponentsDto { components: rows }))
}
