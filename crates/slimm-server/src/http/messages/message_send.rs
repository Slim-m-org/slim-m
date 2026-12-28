// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The send route, split out of `messages.rs` to keep that file under its
//! line budget; mounted from there like `message_get` and `message_history`.

use std::sync::Arc;

use axum::Extension;
use axum::extract::{Path, State};
use slimm_discord::command::{MESSAGE, USER, named};

use super::super::AppState;
use super::super::attachment_ids::parse_attachment_ids;
use super::super::channel_slow_mode::enforce_slow_mode;
use super::super::embeds;
use super::super::error::ApiError;
use super::super::extract::{AuthedLimited, Json, WRITE};
use super::super::in_process::{FromInside, SentAs};
use super::super::interactions::{answer, own_interaction};
use super::super::module_hooks::{Draft, Field, HookPoint, guard_write};
use super::super::new_account;
use super::super::picked::Readers;
use super::super::post_commit::after_commit;
use super::super::thread_care::bring_in;
use super::super::webhooks::{USERNAME_MAX_CHARS, post_name};
use super::message_requests::SendRequest;
use super::{AttachmentDto, MessageDto, parse_uuid, validate_content};
use crate::components::layout::covered_files;
use crate::hub::{CreatedLookups, Event, MessageEvent};
use crate::ids::{ChannelId, InteractionId, MessageId, UserId};
use crate::permissions::Permissions;
use crate::store::{ForwardSource, Interaction, InteractionKind, NewMessage, SendRules, Wake};

/// Sends a message, idempotent by the client-generated message id.
///
/// A nonexistent channel grants no permissions, so this refuses both "you
/// cannot post here" and "no such channel" identically, revealing neither.
/// ATTACH_FILES is only demanded when the send actually carries something, so
/// an ordinary text message never needs it.
///
/// A retry of a send that already succeeded returns the stored message so the
/// client gets its acknowledgement, but must not repeat what already happened
/// once. Fanning it out again would show it twice to anyone whose client does
/// not de-duplicate, and pushing again would wake every idle recipient a
/// second time, outside the debounce window that exists to stop exactly that.
///
/// Push work is handed to a detached background task, because the message is
/// already committed and its response already on the way: a relay outage can
/// never turn a successful send into an error.
///
/// Unlike reactions and polls, attachments can exist the instant a message is
/// created (they were uploaded before this call and just linked inside it), so
/// the echoed response needs its own lookup rather than staying empty the way
/// a fresh message's reactions correctly do.
///
/// A fresh send is also where the channel's slow mode is enforced (see
/// `channel_slow_mode::enforce_slow_mode`), gated on the same `stored_already`
/// this function already computes for the forward check: a retry of a send
/// that already landed must never be refused for arriving "too soon".
/// `embeds` is honoured only from a bot, discarded otherwise. `sent_as` is never the
/// client's to set: see [`SentAs`]. Whom it mentions is honoured only once the message is
/// stored, so that a refused one brings nobody into a private thread.
pub(super) async fn send(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    sent_as: Option<Extension<SentAs>>,
    inside: FromInside,
    Json(req): Json<SendRequest>,
) -> Result<Json<MessageDto>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let attachment_ids = parse_attachment_ids(&req.attachment_ids)?;
    let mut spoiler_ids = parse_attachment_ids(&req.spoiler_attachment_ids)?;
    if spoiler_ids.iter().any(|id| !attachment_ids.contains(id)) {
        return Err(ApiError::BadRequest(
            "spoiler_attachment_ids must be among attachment_ids",
        ));
    }

    // ATTACH_FILES only when the send carries something; the doc says why a missing and a denied channel look alike.
    let mut needed = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    if !attachment_ids.is_empty() {
        needed = needed.union(Permissions::ATTACH_FILES);
    }
    super::super::write_refusal::require(&state, ctx.user_id, channel_id, needed).await?;

    let id = MessageId(parse_uuid(&req.id)?);
    let sent_as = sent_as
        .map(|Extension(sent_as)| sent_as)
        .unwrap_or_default();
    let agent_name = req.agent_name.as_deref();
    let mut under = match sent_as.name.as_deref() {
        None => super::message_agent_names::honored(&state, ctx.user_id, id, agent_name).await?,
        name => post_name(name)?,
    };
    if req.silent && !state.store.is_bot(ctx.user_id).await? {
        return Err(ApiError::BadRequest("silent is for bot accounts only"));
    }
    let silent = req.silent || sent_as.is_silent;
    let mention_only = silent.then(Vec::new);
    let picture = super::super::webhook_pictures::taken(
        sent_as.picture.as_deref(),
        true,
        &state.link_previews,
    );
    let mut embeds = embeds::honored_for_send(&state, (ctx.user_id, &inside), req.embeds).await?;
    let mut components = super::message_components::honored_for_send(
        &state,
        ctx.user_id,
        req.components,
        Readers::All,
    )
    .await?;
    let own = super::message_layouts::Own {
        files: &req.attachment_ids,
        spoilers: &req.spoiler_attachment_ids,
        inside: &inside,
        is_alone: req.content.is_empty() && embeds.is_empty() && components.is_empty(),
    };
    let mut layout =
        super::message_layouts::honored(&state, (ctx.user_id, Readers::All), req.layout, own)
            .await?;
    // Everything that shows a file without the layout asks the file whether it is hidden.
    if let Some(layout) = &layout {
        spoiler_ids.extend(parse_attachment_ids(&covered_files(layout))?);
    }
    // Any of these is a complete message without text; the last two only ever come from a bot.
    let carries_more = !attachment_ids.is_empty()
        || req.forwarded_from_id.is_some()
        || embeds::any_visible(&embeds)
        || !components.is_empty()
        || layout.is_some();
    let content = &*validate_content(&req.content, carries_more)?;
    let reply_to_id = req
        .reply_to_id
        .as_deref()
        .map(|raw| parse_uuid(raw).map(MessageId))
        .transpose()?;
    let mention_reply = req.mention_reply;
    let repost_author =
        super::message_reposts::honored(&state, ctx.user_id, req.repost_of_author_id.as_deref())
            .await?;
    let place = (ctx.user_id, channel_id);
    let press = answered_press(&state, place, req.interaction_id.as_deref()).await?;
    // A retry must not re-authorize what already succeeded; the authoritative check still runs in the transaction.
    let stored_already = state.store.message_including_deleted(id).await?.is_some();
    // Never on a retry: see `enforce_slow_mode`'s own doc for why a second attempt at an id that already landed must not be refused.
    let slow_mode_window_ms = match stored_already {
        true => None,
        false => enforce_slow_mode(&state, channel_id, ctx.user_id).await?,
    };
    let forwarded_from = req.forwarded_from_id.as_deref();
    let forward = forwarded(&state, ctx.user_id, forwarded_from, stored_already).await?;
    if !stored_already {
        let files = !attachment_ids.is_empty();
        new_account::ask_to_send(&state, ctx.user_id, content, files, forward.as_ref()).await?;
    }
    // A command typed as text goes to its bot instead of the channel; again, if a crash kept it from there.
    let plain = !carries_more && reply_to_id.is_none() && named(content).is_some();
    let maybe_command = plain && (!stored_already || state.store.command_is_waiting(id).await?);
    // A retry stores no new text, but may still store the embeds or buttons its first attempt did not.
    let draft = Draft {
        point: HookPoint::PreSend,
        channel_id,
        actor: ctx.user_id,
        reply_to: reply_to_id,
        content: (!stored_already || maybe_command).then_some(content),
        carries_more,
        own_module: None,
    };
    let intercepted = {
        let mut fields = embeds::text_fields(&mut embeds);
        fields.extend(super::message_components::label_fields(&mut components));
        if let Some(layout) = &mut layout {
            fields.extend(super::message_layouts::text_fields(layout));
        }
        let shown = under.as_mut();
        fields.extend(shown.map(|name| Field::new(name, USERNAME_MAX_CHARS)));
        let still_may =
            super::super::write_refusal::require(&state, ctx.user_id, channel_id, needed);
        guard_write(&state, &draft, &mut fields, still_may).await?
    };
    // Spelled out only now, so that it holds what the hooks made of it.
    let spread = match &layout {
        Some(layout) => Some(super::message_layouts::spread(&state, layout)?),
        None => None,
    };
    let content = match spread {
        Some(spread) => {
            (embeds, components) = (spread.embeds, spread.components);
            std::borrow::Cow::Owned(spread.content)
        }
        None => std::borrow::Cow::Borrowed(intercepted.text(content)),
    };
    let content = content.as_ref();
    // After the hook, so that what it changed is also what the bot is given.
    if maybe_command {
        let place = (ctx.user_id, channel_id, id);
        let taken = super::message_commands::run(&state, place, content, slow_mode_window_ms);
        if let Some(taken) = taken.await? {
            return Ok(Json(taken));
        }
    }
    let wake = Wake {
        mention_reply,
        mention_only: mention_only.clone(),
        ..Wake::by(ctx.user_id)
    };
    let presence = state.hub.presence();
    let wake = state
        .push
        .owed(wake, (channel_id, content), (&state.store, &presence))
        .await;
    let sent = state
        .store
        .send_message_with(
            NewMessage {
                channel_id,
                author_id: ctx.user_id,
                id,
                content,
                attachment_ids: &attachment_ids,
                spoiler_ids: &spoiler_ids,
                reply_to_id,
                forward,
            },
            SendRules {
                slow_mode_window_ms,
                read_by_author: true,
                hides_previews: sent_as.hides_previews,
                wake,
            },
        )
        .await?;
    // Before anything else is awaited, or it would undo a "mark as unread" made meanwhile.
    crate::read_announce::announce_author_read(&state.hub, ctx.user_id, &sent);

    if !sent.fresh && state.store.message_is_deleted(id).await? {
        return Ok(Json(MessageDto::deleted(sent.message)));
    }

    if sent.fresh {
        intercepted.save_annotations(&state, id).await;
        bring_in(&state, ctx.user_id, channel_id, &sent_as.mentioned).await;
    }
    // An agent's name also on a retry, which repairs one its first attempt failed to store.
    if sent.fresh || agent_name.is_some() {
        keep_webhook_face(&state, id, under.as_deref(), picture.as_deref()).await;
    }
    if !sent.fresh {
        let stored = state.store.webhook_message_username(id).await;
        under = after_commit("reading its name back", stored);
    }
    // Also on a retry, which repairs a row its first attempt failed to store; before the live frame reads it.
    if let Some(author) = repost_author {
        after_commit(
            "its repost author",
            state.store.set_repost_author(id, author).await,
        );
    }

    // A retry whose words are not the stored ones would lay out something else than was sent.
    if layout.is_some() && sent.message.content != content {
        (layout, embeds, components) = (None, Vec::new(), Vec::new());
    }
    // From what was asked for, so that a row whose reading back fails is still looked for.
    let is_plain = under.is_none()
        && picture.is_none()
        && layout.is_none()
        && press.is_none()
        && repost_author.is_none();
    // Before the live frame, which reads both.
    let layout =
        super::message_layouts::store_and_reload(&state, id, sent.fresh, layout.as_deref());
    let layout = after_commit("its layout", layout.await);
    let command = press
        .as_ref()
        .filter(|press| press.kind == InteractionKind::Command)
        // Nor does a message from before the press answer it, whatever a retry says.
        .filter(|press| sent.message.created_at >= press.created_at);
    if let Some(command) = command {
        after_commit("its command", store_cause(&state, id, command).await);
    }

    // Read once and used twice: the live frame and this response need the same summaries, and a fresh message can already have them.
    let ids = [id];
    let (attachments, forwarded, stored_embeds, stored_components) = tokio::join!(
        state.store.attachments_for_messages(&ids),
        super::message_forwards::summaries(&state.store, &ids),
        embeds::store_and_reload(&state, id, sent.fresh, &embeds),
        super::message_components::store_and_reload(&state, id, sent.fresh, &components),
    );
    let attachments: Vec<_> = after_commit("reading its attachments back", attachments)
        .into_iter()
        .next()
        .map(|(_, summaries)| summaries)
        .unwrap_or_default();
    let forwarded = after_commit("reading its forward back", forwarded)
        .into_iter()
        .next()
        .map(|(_, summary)| summary);
    let stored_embeds = after_commit("its embeds", stored_embeds);
    let stored_components = after_commit("its components", stored_components);

    let reply_ping = match sent.message.reply_to_id.filter(|_| mention_reply) {
        Some(parent) => after_commit(
            "its reply ping",
            super::message_mentions::reply_ping_target(&state, channel_id, ctx.user_id, parent)
                .await,
        ),
        None => None,
    };
    // A person's retry repairs what its first attempt failed to store; a bot's may ask for another `silent`, so the first wins.
    if sent.fresh || !after_commit("asking who sent it", state.store.is_bot(ctx.user_id).await) {
        after_commit(
            "its mentions",
            super::message_mentions::resolve_and_store_under(
                &state,
                channel_id,
                (ctx.user_id, Some(ctx.user_id)),
                sent.message.id,
                &sent.message.content,
                (reply_ping, &[]),
                mention_only.as_deref(),
            )
            .await,
        );
    }

    // An idempotent retry must not fan out or push again; see this function's note.
    if sent.fresh {
        state.hub.publish(Event::Message(MessageEvent::Created {
            message: Arc::new(sent.message.clone()),
            attachments: Arc::new(attachments.clone()),
            forwarded: forwarded.clone().map(Arc::new),
            // An ordinary send never launches an app or carries a poll.
            app_surface: None,
            code_run: None,
            poll: None,
            embeds: Arc::new(stored_embeds.clone()),
            call: None,
            components: Arc::new(stored_components.clone()),
            lookups: Arc::new(
                match is_plain {
                    true => CreatedLookups::of_plain(sent_as.hides_previews),
                    false => CreatedLookups::of_new(sent_as.hides_previews),
                }
                .silenced(silent),
            ),
        }));

        // Cheap in-memory decision only, real work detached; see this function's note.
        state.push.notify_message(
            state.store.clone(),
            crate::push::SentMessage {
                channel_id,
                author_id: ctx.user_id,
                message_id: sent.message.id,
                seq: sent.message.seq,
                content: sent.message.content.clone(),
                presence: state.hub.presence(),
                reply_ping,
                mass_authority: Some(ctx.user_id),
                mention_only,
            },
        );
        // A no-op for an ordinary channel; see `threads::notify_reply`.
        super::super::threads::notify_reply(&state, channel_id).await;
    }

    let mut dto: MessageDto = sent.message.into();
    dto.attachments = attachments.into_iter().map(AttachmentDto::from).collect();
    dto.forwarded = forwarded
        .map(|summary| super::message_forwards::ForwardedDto::new(&state.link_previews, summary));
    dto.embeds = embeds::dtos_from_stored(&state.link_previews, stored_embeds);
    dto.components = stored_components;
    dto.webhook_username = under;
    dto.webhook_avatar_token = picture.and_then(|url| state.link_previews.embed_image_token(&url));
    dto.link_previews_removed = sent_as.hides_previews;
    dto.silent = silent;
    dto.repost_of_author_id = repost_author.map(|author| author.to_string());
    dto.layout = layout.map(|layout| super::message_layouts::dtos(&state.link_previews, layout));
    if let Some(press) = &press {
        // Sent is sent: only the wait of the person's control depends on this.
        if answer(&state, press).await.is_err() {
            tracing::warn!("a press was answered but not marked so");
        }
    }
    Ok(Json(dto))
}

/// The press or command this message answers, which must be the sender's own.
async fn answered_press(
    state: &AppState,
    (bot, channel): (UserId, ChannelId),
    named: Option<&str>,
) -> Result<Option<Interaction>, ApiError> {
    let Some(raw) = named else {
        return Ok(None);
    };
    let press = InteractionId(parse_uuid(raw)?);
    Ok(Some(own_interaction(state, bot, channel, press).await?))
}

/// What a forward copies; a retry has it already, but a malformed id is still a 400 there.
async fn forwarded(
    state: &AppState,
    sender: UserId,
    named: Option<&str>,
    stored_already: bool,
) -> Result<Option<ForwardSource>, ApiError> {
    let named = named.map(parse_uuid).transpose()?.map(MessageId);
    let Some(named) = named.filter(|_| !stored_already) else {
        return Ok(None);
    };
    let source = super::message_forwards::resolve(state, sender, named).await?;
    Ok(Some(source))
}

/// The name and picture a webhook's post is shown with.
async fn keep_webhook_face(
    state: &AppState,
    id: MessageId,
    name: Option<&str>,
    picture: Option<&str>,
) {
    if let Some(name) = name {
        let stored = state.store.set_webhook_message_username(id, name).await;
        after_commit("its name", stored);
    }
    if let Some(url) = picture {
        let stored = state.store.set_webhook_message_picture(id, url).await;
        after_commit("its picture", stored);
    }
}

/// Remembers which command message `id` answers, and who ran it, unless the bot told that
/// person in private first: then nobody else is to learn of it.
async fn store_cause(state: &AppState, id: MessageId, command: &Interaction) -> anyhow::Result<()> {
    if answered_privately(state, command).await? {
        return Ok(());
    }
    let kind = match command.command_kind {
        Some(USER) => "user",
        Some(MESSAGE) => "message",
        _ => "chat",
    };
    let named = (command.custom_id.as_str(), kind);
    let person = command.clicker_id;
    state.store.set_command_cause(id, person, named).await
}

async fn answered_privately(state: &AppState, command: &Interaction) -> anyhow::Result<bool> {
    let answer = state.store.discord_answer(command.id).await?;
    if answer.is_some_and(|answer| answer.ephemeral) {
        return Ok(true);
    }
    let held = state.hub.private_messages();
    let anchor = MessageId(command.id.0);
    let mut told = held.of(command.bot_id).into_iter();
    Ok(told.any(|id| {
        held.get(id)
            .is_some_and(|held| held.message.in_reply_to_id == anchor)
    }))
}
