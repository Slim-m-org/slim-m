// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Building the `message.created`/`message.edited` wire frames, split out of
//! [`super::authorization::authorize`] when adding `mentions_me`'s own
//! per-connection lookup pushed that file past the 500-line hard ceiling.
//!
//! `Err(())` stands in for [`super::authorization::Authorization::Unknown`]:
//! a failed store read here is unresolved, not "no mention", the same
//! discipline `MessageEvent::ReactionsChanged` already follows in `authorization.rs`
//! for its own fresh-per-event store read.

use super::super::apps::AppSurfaceDto;
use super::super::embeds;
use super::super::link_preview::LinkPreviews;
use super::super::message_dto::{CallDto, CodeRunDto, ViaModuleDto};
use super::super::messages::message_forwards::ForwardedDto;
use super::super::messages::message_layouts;
use super::super::polls::PollDto;
use super::{AttachmentDto, MessageDto, frames::ServerFrame};
use crate::hub::{CreatedFacts, CreatedLookups, Event, MessageEvent};
use crate::ids::UserId;
use crate::store::{
    AppSurface, AttachmentSummary, CallRecord, CodeRunSummary, CommandCause, Embed, ForwardSummary,
    Message, Poll, Store,
};

/// Everything about a freshly created message that the bare row cannot
/// express, bundled so [`created`] stays within the positional-parameter
/// limit. Every field is resolved once by the sender - see
/// [`crate::hub::MessageEvent::Created`] - rather than queried here per
/// subscriber: most messages launch no app and carry no poll, and this runs
/// once per delivered message per connection.
pub(super) struct MessageExtras {
    pub attachments: Vec<AttachmentSummary>,
    pub forwarded: Option<ForwardSummary>,
    pub app_surface: Option<AppSurface>,
    pub code_run: Option<CodeRunSummary>,
    pub poll: Option<Poll>,
    /// Raw; image tokens resolve here, per connection.
    pub embeds: Vec<Embed>,
    pub call: Option<CallRecord>,
    pub components: Vec<crate::components::ComponentRow>,
    pub without_previews: bool,
    pub silent: bool,
}

/// [`created`] for a [`MessageEvent::Created`], cloning its shared payload only
/// here, past every filter in `authorize`; anything else is unresolved.
pub(super) async fn created_from_event(
    store: &Store,
    link_previews: &LinkPreviews,
    viewer: UserId,
    event: Event,
) -> Result<ServerFrame, ()> {
    let Event::Message(MessageEvent::Created {
        message,
        attachments,
        forwarded,
        app_surface,
        code_run,
        poll,
        embeds,
        call,
        components,
        lookups,
    }) = event
    else {
        return Err(());
    };
    let facts = lookups.get(store, message.id).await.map_err(|_| ())?;
    let extras = MessageExtras {
        attachments: (*attachments).clone(),
        forwarded: forwarded.map(|f| (*f).clone()),
        app_surface: app_surface.map(|s| (*s).clone()),
        code_run: code_run.map(|c| (*c).clone()),
        poll: poll.map(|p| (*p).clone()),
        embeds: (*embeds).clone(),
        call: call.map(|c| (*c).clone()),
        components: (*components).clone(),
        without_previews: lookups.sent_without_previews(),
        silent: lookups.is_silent(),
    };
    let repost_author = store
        .repost_author_for_viewer(viewer, facts.repost_author)
        .await
        .map_err(|_| ())?;
    let mentions_me = facts.mentioned.contains(&viewer);
    let command = command_for(store, viewer, facts).await?;
    let of_viewer = (mentions_me, repost_author, command);
    Ok(created(
        link_previews,
        (*message).clone(),
        extras,
        facts,
        of_viewer,
    ))
}

/// The frame for a freshly sent message. `mentions_me` and the webhook label
/// come from the event's shared [`crate::hub::CreatedLookups`], so a hundred
/// connections cost two store reads instead of two hundred.
fn created(
    link_previews: &LinkPreviews,
    message: Message,
    extras: MessageExtras,
    facts: &CreatedFacts,
    (mentions_me, repost_author, command): (bool, Option<UserId>, Option<CommandCause>),
) -> ServerFrame {
    let channel_id = message.channel_id.to_string();
    let seq = message.seq.0;
    let mut dto = MessageDto::from(message);
    dto.attachments = extras
        .attachments
        .into_iter()
        .map(AttachmentDto::from)
        .collect();
    let forwarded = extras.forwarded;
    dto.forwarded = forwarded.map(|summary| ForwardedDto::new(link_previews, summary));
    // Without these an app or a poll arrives blank until the next cold read.
    dto.app_surface = extras.app_surface.map(AppSurfaceDto::from);
    dto.poll = extras.poll.map(PollDto::from);
    dto.embeds = embeds::dtos_from_stored(link_previews, extras.embeds);
    dto.components = extras.components;
    dto.link_previews_removed = extras.without_previews;
    dto.silent = extras.silent;
    if let Some(run) = extras.code_run {
        dto.code_runs = vec![CodeRunDto {
            block_index: run.block_index,
            module_id: run.module_id,
            command: run.command,
            ok: run.ok,
            output: run.output,
            ran_by: run.ran_by.map(|u| u.to_string()),
            ran_at: run.ran_at,
        }];
    }
    dto.mentions_me = mentions_me;
    with_facts(&mut dto, link_previews, facts);
    dto.via_command = command.map(Into::into);
    dto.repost_of_author_id = repost_author.map(|author| author.to_string());
    // Without this a call arrives blank until the next cold read.
    dto.call = extras.call.map(CallDto::from);
    ServerFrame::MessageCreated {
        channel_id,
        seq,
        message: dto,
    }
}

/// What a fresh and an edited message are told alike, whoever reads them.
fn with_facts(dto: &mut MessageDto, link_previews: &LinkPreviews, facts: &CreatedFacts) {
    dto.webhook_username = facts.webhook_username.clone();
    let picture = facts.webhook_picture.as_deref();
    dto.webhook_avatar_token = picture.and_then(|url| link_previews.embed_image_token(url));
    dto.via_module = facts.module_origin.clone().map(ViaModuleDto::from);
    let layout = facts.layout.clone();
    dto.layout = layout.map(|layout| message_layouts::dtos(link_previews, layout));
    dto.copied_mentions = facts.copied_mentions.clone();
    dto.synced_as(facts.on_discord);
}

/// Which command the message answers and who ran it, for a person; a bot is not told.
async fn command_for(
    store: &Store,
    viewer: UserId,
    facts: &CreatedFacts,
) -> Result<Option<CommandCause>, ()> {
    let Some(command) = &facts.command else {
        return Ok(None);
    };
    let is_bot = store.is_bot(viewer).await.map_err(|_| ())?;
    Ok((!is_bot).then(|| command.clone()))
}

/// [`created`]'s own sibling for an edit, sharing its lookups, which carries the message-op
/// stream's own `op_seq` rather than nothing extra.
pub(super) async fn edited(
    (store, link_previews): (&Store, &LinkPreviews),
    viewer: UserId,
    message: Message,
    (op_seq, forwarded, call): (i64, Option<ForwardSummary>, Option<CallRecord>),
    lookups: &CreatedLookups,
) -> Result<ServerFrame, ()> {
    let channel_id = message.channel_id.to_string();
    let seq = message.seq.0;
    let message_id = message.id;
    let mut dto = MessageDto::from(message);
    dto.forwarded = forwarded.map(|summary| ForwardedDto::new(link_previews, summary));
    dto.call = call.map(CallDto::from);
    let facts = lookups.get(store, message_id).await.map_err(|_| ())?;
    with_facts(&mut dto, link_previews, facts);
    let command = command_for(store, viewer, facts).await?;
    dto.via_command = command.map(Into::into);
    dto.repost_of_author_id = store
        .repost_author_for_viewer(viewer, facts.repost_author)
        .await
        .map_err(|_| ())?
        .map(|author| author.to_string());
    dto.mentions_me = facts.mentioned.contains(&viewer);
    dto.link_previews_removed = lookups
        .previews_removed(store, message_id)
        .await
        .map_err(|_| ())?;
    Ok(ServerFrame::MessageEdited {
        channel_id,
        seq,
        op_seq: Some(op_seq),
        message: dto,
    })
}
