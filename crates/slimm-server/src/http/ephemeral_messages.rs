// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot answers one member privately. Nothing is stored: the message goes
//! out over the hub to that member's own connections and is gone on reload.
//! See docs/decisions/0037-ephemeral-bot-messages.md.

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::routing::{post, put};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::AppState;
use super::attachment_ids::parse_attachment_ids;
use super::embeds::{EmbedDto, RawEmbed, any_visible, build_embeds, resolve_tokens};
use super::ephemeral_anchor::{Target, resolve};
use super::error::ApiError;
use super::extract::{AuthedLimited, Json, WRITE};
use super::message_dto::AttachmentDto;
use super::messages::message_components::honored_for_send;
use super::messages::message_layouts::{self, Own, PieceDto};
use super::messages::{parse_uuid, validate_content};
use super::picked::Readers;
use crate::components::ComponentRow;
use crate::components::layout::{Piece, covered_files};
use crate::ephemeral::{EphemeralEmbed, EphemeralLayout, EphemeralMessage};
use crate::hub::Event;
use crate::ids::{ChannelId, InteractionId, MessageId, UserId};
use crate::permissions::Permissions;
use crate::store::{AttachmentSummary, Embed, NewEmbed};
use std::sync::Arc;

const BODY_LIMIT: usize = 64 * 1024;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route(
            "/channels/{channelId}/ephemeral-messages",
            post(send_ephemeral),
        )
        .route(
            "/channels/{channelId}/ephemeral-messages/{messageId}",
            put(replace_ephemeral),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Deserialize)]
struct SendEphemeralRequest {
    /// The member's own message being answered; its author is the recipient.
    #[serde(default)]
    in_reply_to_id: Option<String>,
    /// Or a button press on this bot's message; the presser is the recipient.
    #[serde(default)]
    interaction_id: Option<String>,
    content: String,
    /// Existing files, by id, that the recipient can already fetch.
    #[serde(default)]
    attachment_ids: Vec<String>,
    #[serde(default)]
    embeds: Vec<RawEmbed>,
    /// Buttons and menus only the recipient sees and can use, for as long as an interaction lives.
    #[serde(default)]
    components: Vec<ComponentRow>,
    /// The whole message as a layout, instead of `content`, `embeds` and `components`.
    #[serde(default)]
    layout: Option<Vec<Piece>>,
}

/// The whole new form of a private message; its files stay as they are.
#[derive(Deserialize)]
struct ReplaceEphemeralRequest {
    content: String,
    #[serde(default)]
    embeds: Vec<RawEmbed>,
    #[serde(default)]
    components: Vec<ComponentRow>,
    /// The whole message as a layout, instead of `content`, `embeds` and `components`.
    #[serde(default)]
    layout: Option<Vec<Piece>>,
    /// The press on this message that the change answers, if any.
    #[serde(default)]
    interaction_id: Option<String>,
}

/// The wire shape of an ephemeral message, on the REST reply and the live frame.
#[derive(Serialize)]
pub(crate) struct EphemeralMessageDto {
    id: String,
    channel_id: String,
    author_id: String,
    author_display_name: String,
    content: String,
    in_reply_to_id: String,
    created_at: i64,
    attachments: Vec<AttachmentDto>,
    embeds: Vec<EmbedDto>,
    components: Vec<ComponentRow>,
    #[serde(skip_serializing_if = "Option::is_none")]
    layout: Option<Vec<PieceDto>>,
}

impl From<&EphemeralMessage> for EphemeralMessageDto {
    fn from(m: &EphemeralMessage) -> Self {
        Self {
            id: m.id.to_string(),
            channel_id: m.channel_id.to_string(),
            author_id: m.author_id.to_string(),
            author_display_name: m.author_display_name.clone(),
            content: m.content.clone(),
            in_reply_to_id: m.in_reply_to_id.to_string(),
            created_at: m.created_at,
            attachments: m
                .attachments
                .iter()
                .cloned()
                .map(AttachmentDto::from)
                .collect(),
            embeds: m.embeds.iter().cloned().map(EmbedDto::from).collect(),
            components: m.components.clone(),
            layout: m.layout.as_ref().map(|layout| layout.shown.clone()),
        }
    }
}

/// What a bot wants shown, as it came in.
struct Sent {
    content: String,
    embeds: Vec<RawEmbed>,
    components: Vec<ComponentRow>,
    layout: Option<Vec<Piece>>,
}

/// The same, checked and ready to be held.
struct Shown {
    content: String,
    embeds: Vec<EphemeralEmbed>,
    components: Vec<ComponentRow>,
    layout: Option<EphemeralLayout>,
}

impl Shown {
    async fn of(
        state: &AppState,
        (bot, reader): (UserId, UserId),
        sent: Sent,
        files: &[String],
    ) -> Result<Self, ApiError> {
        let own = Own {
            files,
            spoilers: &[],
            is_alone: sent.content.is_empty()
                && sent.embeds.is_empty()
                && sent.components.is_empty(),
        };
        let resolved = |embeds: Vec<NewEmbed>| {
            let embeds = embeds.into_iter().map(Embed::from).collect();
            resolve_tokens(&state.link_previews, embeds)
        };
        let readers = Readers::Only(reader);
        let layout = message_layouts::honored(state, (bot, readers), sent.layout, own).await?;
        if let Some(pieces) = layout {
            let spread = message_layouts::spread(state, &pieces)?;
            let shown = message_layouts::dtos(&state.link_previews, pieces.clone());
            return Ok(Self {
                content: spread.content,
                embeds: resolved(spread.embeds),
                components: spread.components,
                layout: Some(EphemeralLayout { pieces, shown }),
            });
        }
        let embeds = build_embeds(sent.embeds, &state.link_previews)?;
        let components =
            honored_for_send(state, bot, sent.components, Readers::Only(reader)).await?;
        let carries_more = !files.is_empty() || any_visible(&embeds) || !components.is_empty();
        Ok(Self {
            content: validate_content(&sent.content, carries_more)?.into_owned(),
            embeds: resolved(embeds),
            components,
            layout: None,
        })
    }

    /// Hides the files that the layout hides, for an app that shows them without it.
    fn cover(&self, mut files: Vec<AttachmentSummary>) -> Vec<AttachmentSummary> {
        let pieces = self.layout.iter().flat_map(|layout| &layout.pieces);
        let covered = covered_files(&pieces.cloned().collect::<Vec<_>>());
        for file in &mut files {
            file.spoiler = covered.contains(&file.id);
        }
        files
    }
}

/// Only a bot, and only to the author of a recent message addressed to it (see
/// `ephemeral_anchor`), at most [`crate::ephemeral::MAX_PER_ANCHOR`] times per message. Every
/// refusal that would reveal another account's state is the same 403 or 404.
async fn send_ephemeral(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<SendEphemeralRequest>,
) -> Result<Json<EphemeralMessageDto>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let target = match (&req.in_reply_to_id, &req.interaction_id) {
        (Some(id), None) => Target::Message(MessageId(parse_uuid(id)?)),
        (None, Some(id)) => Target::Press(InteractionId(parse_uuid(id)?)),
        _ => {
            return Err(ApiError::BadRequest(
                "send exactly one of in_reply_to_id and interaction_id",
            ));
        }
    };
    let attachment_ids = parse_attachment_ids(&req.attachment_ids)?;
    let sent = Sent {
        content: req.content,
        embeds: req.embeds,
        components: req.components,
        layout: req.layout,
    };
    if !state.store.is_bot(ctx.user_id).await? {
        return Err(ApiError::Forbidden);
    }
    let mut needed = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    if !attachment_ids.is_empty() {
        needed = needed.union(Permissions::ATTACH_FILES);
    }
    if !state
        .store
        .has_permission(ctx.user_id, channel_id, needed)
        .await?
    {
        return Err(ApiError::Forbidden);
    }
    let anchor = resolve(&state, ctx.user_id, channel_id, target).await?;
    let recipient_id = anchor.recipient_id;
    if !state
        .store
        .has_permission(recipient_id, channel_id, Permissions::VIEW_CHANNEL)
        .await?
    {
        return Err(ApiError::Forbidden);
    }
    let between = (ctx.user_id, recipient_id);
    let shown = Shown::of(&state, between, sent, &req.attachment_ids).await?;
    let attachments = fetchable_by_both(&state, ctx.user_id, recipient_id, &attachment_ids).await?;
    let now = crate::store::now_ms();
    let charged =
        state
            .hub
            .ephemeral_budget()
            .try_charge(ctx.user_id, anchor.id, anchor.expires_at, now);
    if !charged {
        return Err(ApiError::TooManyRequests);
    }
    let author = state
        .store
        .user_profile(ctx.user_id)
        .await?
        .ok_or(ApiError::Forbidden)?;
    let message = Arc::new(EphemeralMessage {
        id: MessageId(Uuid::now_v7()),
        channel_id,
        author_id: ctx.user_id,
        author_display_name: author.display_name,
        in_reply_to_id: anchor.in_reply_to_id,
        created_at: now,
        attachments: shown.cover(attachments),
        content: shown.content,
        embeds: shown.embeds,
        components: shown.components,
        layout: shown.layout,
    });
    let dto = EphemeralMessageDto::from(message.as_ref());
    let held = state.hub.private_messages();
    held.hold(recipient_id, message.clone());
    state.hub.publish(Event::EphemeralMessage {
        recipient_id,
        message,
    });
    if let Some(press) = anchor.press {
        // Already shown: a refusal now would make the bot send it twice.
        let told = super::interactions::answer_from_bot(&state, ctx.user_id, channel_id, press);
        if told.await.is_err() {
            tracing::warn!("a press was answered but not marked so");
        }
    }
    Ok(Json(dto))
}

/// The bot that sent a private message shows its recipient a new form of it, under the same id.
/// Nobody else learns that either exists: every refusal is the same 404.
async fn replace_ephemeral(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path((channel_id, message_id)): Path<(String, String)>,
    State(state): State<AppState>,
    Json(req): Json<ReplaceEphemeralRequest>,
) -> Result<Json<EphemeralMessageDto>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let id = MessageId(parse_uuid(&message_id)?);
    let held = state.hub.private_messages();
    let before = held.get(id).filter(|held| {
        held.message.author_id == ctx.user_id && held.message.channel_id == channel_id
    });
    let before = before.ok_or(ApiError::NotFound("message not found"))?;
    let needed = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    let may = |user, needed| state.store.has_permission(user, channel_id, needed);
    if !may(ctx.user_id, needed).await?
        || !may(before.recipient_id, Permissions::VIEW_CHANNEL).await?
    {
        return Err(ApiError::Forbidden);
    }
    let sent = Sent {
        content: req.content,
        embeds: req.embeds,
        components: req.components,
        layout: req.layout,
    };
    let between = (ctx.user_id, before.recipient_id);
    let files = before.message.attachments.iter();
    let files: Vec<String> = files.map(|file| file.id.clone()).collect();
    let shown = Shown::of(&state, between, sent, &files).await?;
    let message = Arc::new(EphemeralMessage {
        attachments: shown.cover(before.message.attachments.clone()),
        content: shown.content,
        embeds: shown.embeds,
        components: shown.components,
        layout: shown.layout,
        ..EphemeralMessage::clone(&before.message)
    });
    let dto = EphemeralMessageDto::from(message.as_ref());
    held.hold(before.recipient_id, message.clone());
    state.hub.publish(Event::EphemeralMessage {
        recipient_id: before.recipient_id,
        message,
    });
    if let Some(press) = &req.interaction_id {
        let press = InteractionId(parse_uuid(press)?);
        super::interactions::answer_from_bot(&state, ctx.user_id, channel_id, press).await?;
    }
    Ok(Json(dto))
}

/// Summaries of `ids`, each of which the bot and the recipient can both fetch
/// already. An ephemeral message is never stored, so it cannot make a file
/// fetchable; anything else is one 400 that does not say which side failed.
/// Each carries the bot's own voice mark, as a stored send would.
async fn fetchable_by_both(
    state: &AppState,
    bot_id: UserId,
    recipient_id: UserId,
    ids: &[Vec<u8>],
) -> Result<Vec<AttachmentSummary>, ApiError> {
    let mut summaries = Vec::with_capacity(ids.len());
    for id in ids {
        let allowed = state.store.can_fetch_attachment(bot_id, id).await?
            && state.store.can_fetch_attachment(recipient_id, id).await?;
        let summary = state.store.attachment_summary(id).await?;
        match summary {
            Some(mut summary) if allowed => {
                summary.original = None;
                summary.voice = state.store.uploaded_voice(id, bot_id).await?;
                summaries.push(summary);
            }
            _ => {
                return Err(ApiError::BadRequest(
                    "an attachment must already be visible to the member",
                ));
            }
        }
    }
    Ok(summaries)
}
