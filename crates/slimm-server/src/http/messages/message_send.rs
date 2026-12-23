// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The send route, split out of `messages.rs` to keep that file under its
//! line budget; mounted from there like `message_get` and `message_history`.

use std::sync::Arc;

use axum::Extension;
use axum::extract::{Path, State};
use slimm_discord::command::named;

use super::super::AppState;
use super::super::attachment_ids::parse_attachment_ids;
use super::super::channel_slow_mode::enforce_slow_mode;
use super::super::embeds;
use super::super::error::ApiError;
use super::super::extract::{AuthedLimited, Json, WRITE};
use super::super::in_process::{FromInside, SentAs};
use super::super::module_hooks::{Draft, Field, HookPoint, guard_write};
use super::super::post_commit::after_commit;
use super::super::thread_care::bring_in;
use super::super::webhooks::{USERNAME_MAX_CHARS, post_name};
use super::message_requests::SendRequest;
use super::{AttachmentDto, MessageDto, parse_uuid, validate_content};
use crate::hub::{CreatedLookups, Event, MessageEvent};
use crate::ids::{ChannelId, MessageId};
use crate::permissions::Permissions;
use crate::store::{NewMessage, SendRules};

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
    let spoiler_ids = parse_attachment_ids(&req.spoiler_attachment_ids)?;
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
    let mut under = post_name(sent_as.name.as_deref())?;
    let mut embeds = embeds::honored_for_send(&state, (ctx.user_id, &inside), req.embeds).await?;
    let mut components =
        super::message_components::honored_for_send(&state, ctx.user_id, req.components).await?;
    // Any of these is a complete message without text; the last two only ever come from a bot.
    let carries_more = !attachment_ids.is_empty()
        || req.forwarded_from_id.is_some()
        || embeds::any_visible(&embeds)
        || !components.is_empty();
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
    // A retry must not re-authorize what already succeeded; the authoritative check still runs in the transaction.
    let stored_already = state.store.message_including_deleted(id).await?.is_some();
    // Never on a retry: see `enforce_slow_mode`'s own doc for why a second attempt at an id that already landed must not be refused.
    let slow_mode_window_ms = match stored_already {
        true => None,
        false => enforce_slow_mode(&state, channel_id, ctx.user_id).await?,
    };
    let forward = match &req.forwarded_from_id {
        // Parsed even on a retry, so a malformed id is still a 400.
        Some(raw) => {
            let named = MessageId(parse_uuid(raw)?);
            match stored_already {
                true => None,
                false => Some(super::message_forwards::resolve(&state, ctx.user_id, named).await?),
            }
        }
        None => None,
    };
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
        let shown = under.as_mut();
        fields.extend(shown.map(|name| Field::new(name, USERNAME_MAX_CHARS)));
        guard_write(&state, &draft, &mut fields).await?
    };
    let content = intercepted.text(content);
    // After the hook, so that what it changed is also what the bot is given.
    if maybe_command {
        let place = (ctx.user_id, channel_id, id);
        let taken = super::message_commands::run(&state, place, content, slow_mode_window_ms);
        if let Some(taken) = taken.await? {
            return Ok(Json(taken));
        }
    }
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
                hides_previews: sent_as.hides_previews,
            },
        )
        .await?;

    if !sent.fresh && state.store.message_is_deleted(id).await? {
        return Ok(Json(MessageDto::deleted(sent.message)));
    }

    if sent.fresh {
        intercepted.save_annotations(&state, id).await;
        if let Some(name) = &under {
            let stored = state.store.set_webhook_message_username(id, name).await;
            after_commit("its name", stored);
        }
        bring_in(&state, ctx.user_id, channel_id, &sent_as.mentioned).await;
    }
    // Also on a retry, which repairs a row its first attempt failed to store; before the live frame reads it.
    if let Some(author) = repost_author {
        after_commit(
            "its repost author",
            state.store.set_repost_author(id, author).await,
        );
    }

    // Read once and used twice: the live frame and this response need the same summaries, and a fresh message can already have them.
    let ids = [id];
    let (attachments, forwarded, stored_embeds, stored_components) = tokio::join!(
        state.store.attachments_for_messages(&ids),
        state.store.forwards_for_messages(&ids),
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
    // Also on a retry, which repairs mentions its first attempt failed to store; resolving is idempotent.
    after_commit(
        "its mentions",
        super::message_mentions::resolve_and_store(
            &state,
            channel_id,
            ctx.user_id,
            sent.message.id,
            &sent.message.content,
            reply_ping,
        )
        .await,
    );

    // An idempotent retry must not fan out or push again; see this function's note.
    if sent.fresh {
        super::super::read_sync::advance_for_author(&state, ctx.user_id, &sent.message).await;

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
            lookups: Arc::new(CreatedLookups::of_new(sent_as.hides_previews)),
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
                mention_only: None,
            },
        );
        // A no-op for an ordinary channel; see `threads::notify_reply`.
        super::super::threads::notify_reply(&state, channel_id).await;
    }

    let mut dto: MessageDto = sent.message.into();
    dto.attachments = attachments.into_iter().map(AttachmentDto::from).collect();
    dto.forwarded = forwarded.map(Into::into);
    dto.embeds = embeds::dtos_from_stored(&state.link_previews, stored_embeds);
    dto.components = stored_components;
    dto.webhook_username = under;
    dto.link_previews_removed = sent_as.hides_previews;
    dto.repost_of_author_id = repost_author.map(|author| author.to_string());
    Ok(Json(dto))
}
