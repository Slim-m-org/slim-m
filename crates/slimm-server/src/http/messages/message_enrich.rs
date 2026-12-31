// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Turning a page of stored messages into the DTOs every read route answers
//! with, reactions and polls attached.
//!
//! Split out of [`super`] when that file crossed the 500-line hard
//! ceiling. Its own file rather than a section of that one because it belongs
//! to no single route: list, full-text search, sync and the pinned-message
//! list all enrich a page the same way, and doing it per route is how the
//! `/sync` deltas once came back with an empty `reactions` array while the
//! same message fetched by list carried them. Forwards are attached here
//! for that same reason.

use super::super::AppState;
use super::super::embeds;
use super::message_dto::{CallDto, CodeRunDto, ViaModuleDto};
use super::{AttachmentDto, MessageDto, ReactionDto};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::Message;

/// Batch-attaches each message's reaction summary and, if it carries one,
/// its poll, to its DTO - in a fixed small number of queries rather than one
/// per row, which only bites once a channel has real traffic. Shared by
/// [`list`], the full-text search route, sync, and the pinned-message list,
/// which all enrich a page of messages the same way.
pub(crate) async fn with_reactions(
    state: &AppState,
    viewer: UserId,
    mut messages: Vec<Message>,
) -> anyhow::Result<Vec<MessageDto>> {
    state
        .store
        .restore_blocked_message_authors(viewer, &mut messages)
        .await?;
    let ids: Vec<MessageId> = messages.iter().map(|m| m.id).collect();
    // Four reads at a time: a page's reads are independent, but all of them at once would take most of the 8-connection pool.
    let (
        mut by_message,
        mut attachments_by_message,
        mut threads_by_message,
        mut forwards_by_message,
    ) = tokio::try_join!(
        state.store.reactions_for_messages(&ids, viewer),
        state.store.attachments_for_messages(&ids),
        state.store.thread_summaries_for_messages(&ids),
        super::message_forwards::for_messages(state, &ids),
    )?;
    let (
        mut code_runs_by_message,
        mut calls_by_message,
        mut embeds_by_message,
        mut webhook_usernames,
        has_bot_marks,
    ) = tokio::try_join!(
        state.store.code_runs_for_messages(&ids),
        state.store.calls_for_messages(&ids),
        embeds::stored_embeds_of(state, &ids),
        state.store.webhook_usernames_for_messages(&ids),
        state.store.has_bot_marks(),
    )?;
    // The thread unread counts need the thread channels found above; empty when no message on this page has a thread.
    let thread_channel_ids: Vec<ChannelId> = threads_by_message
        .iter()
        .map(|(_, s)| s.channel_id)
        .collect();
    let (mut module_origins, mut components_by_message, mentioned, unread_by_channel) = tokio::try_join!(
        state.store.module_origins_for_messages(&ids),
        state.store.components_for_messages(&ids),
        state.store.mentioned_messages_for(viewer, &ids),
        state
            .store
            .thread_unread_counts(&thread_channel_ids, viewer),
    )?;
    let marked = if has_bot_marks { &ids[..] } else { &[] };
    let (mut webhook_pictures, mut layouts, mut commands) = tokio::try_join!(
        super::super::webhook_pictures::of(&state.store, marked),
        super::message_layouts::stored_of(state, marked),
        state.store.command_causes_for_messages(marked),
    )?;
    // Who ran a command is for people to read; a bot learns it only of its own commands.
    if !commands.is_empty() && state.store.is_bot(viewer).await? {
        commands.clear();
    }
    let previews_removed = state.store.link_preview_suppressed_among(&ids).await?;
    let mut repost_authors = state.store.repost_authors_for_messages(&ids).await?;
    state
        .store
        .anonymize_deleted_repost_authors(viewer, &mut repost_authors)
        .await?;

    let mut copied_mentions = state.store.mentions_in_messages(&ids).await?;
    let places: Vec<_> = messages
        .iter()
        .map(|m| (m.id, m.channel_id, m.seq))
        .collect();
    let on_discord = state.store.on_discord(&places).await?;

    let mut dtos: Vec<MessageDto> = Vec::with_capacity(messages.len());
    for message in messages {
        let id = message.id;
        let mut dto = MessageDto::from(message);
        if let Some(pos) = by_message.iter().position(|(mid, _)| *mid == id) {
            let (_, summaries) = by_message.swap_remove(pos);
            dto.reactions = summaries
                .into_iter()
                .map(|s| ReactionDto {
                    emoji: s.emoji,
                    count: s.count,
                    reacted: s.reacted,
                })
                .collect();
        }
        if let Some(pos) = attachments_by_message
            .iter()
            .position(|(mid, _)| *mid == id)
        {
            let (_, summaries) = attachments_by_message.swap_remove(pos);
            dto.attachments = summaries.into_iter().map(AttachmentDto::from).collect();
        }
        if let Some(pos) = threads_by_message.iter().position(|(mid, _)| *mid == id) {
            let (_, summary) = threads_by_message.swap_remove(pos);
            dto.thread_unread_count = Some(
                unread_by_channel
                    .iter()
                    .find(|(cid, _)| *cid == summary.channel_id)
                    .map(|(_, count)| *count)
                    .unwrap_or(0),
            );
            dto.thread_channel_id = Some(summary.channel_id.to_string());
            dto.thread_reply_count = Some(summary.reply_count);
            dto.thread_last_reply_at = summary.last_reply_at;
        }
        if let Some(pos) = calls_by_message.iter().position(|(mid, _)| *mid == id) {
            let (_, record) = calls_by_message.swap_remove(pos);
            dto.call = Some(CallDto::from(record));
        }
        if let Some(pos) = code_runs_by_message.iter().position(|(mid, _)| *mid == id) {
            let (_, runs) = code_runs_by_message.swap_remove(pos);
            dto.code_runs = runs
                .into_iter()
                .map(|r| CodeRunDto {
                    block_index: r.block_index,
                    module_id: r.module_id,
                    command: r.command,
                    ok: r.ok,
                    output: r.output,
                    ran_by: r.ran_by.map(|u| u.to_string()),
                    ran_at: r.ran_at,
                })
                .collect();
        }
        dto.forwarded = forwards_by_message.remove(&id);
        dto.layout = layouts
            .remove(&id)
            .map(|layout| super::message_layouts::dtos(&state.link_previews, layout));
        dto.via_command = commands.remove(&id).map(Into::into);
        dto.copied_mentions = copied_mentions.remove(&id).unwrap_or_default();
        dto.synced_as(on_discord.get(&id).copied().unwrap_or_default());
        dto.mentions_me = mentioned.contains(&id);
        dto.link_previews_removed = previews_removed.contains(&id);
        dto.webhook_username = webhook_usernames.remove(&id);
        dto.webhook_avatar_token = webhook_pictures
            .remove(&id)
            .flatten()
            .and_then(|url| state.link_previews.embed_image_token(&url));
        dto.via_module = module_origins.remove(&id).map(ViaModuleDto::from);
        dto.repost_of_author_id = repost_authors.remove(&id).map(|author| author.to_string());
        if let Some(pos) = embeds_by_message.iter().position(|(mid, _)| *mid == id) {
            let (_, stored) = embeds_by_message.swap_remove(pos);
            dto.embeds = embeds::dtos_from_stored(&state.link_previews, stored);
        }
        if let Some(pos) = components_by_message.iter().position(|(mid, _)| *mid == id) {
            dto.components = components_by_message.swap_remove(pos).1;
        }
        dtos.push(dto);
    }
    // Paired positionally: the loop above pushes one `dtos` entry per `ids` entry.
    super::super::polls::attach_polls(&state.store, viewer, &ids, &mut dtos).await?;
    super::super::apps::attach_app_surfaces(&state.store, &ids, &mut dtos).await?;
    Ok(dtos)
}
