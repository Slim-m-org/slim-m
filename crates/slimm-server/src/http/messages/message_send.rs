// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The send route, split out of `messages.rs` to keep that file under its
//! line budget; mounted from there like `message_get` and `message_history`.

use axum::Extension;
use axum::extract::{Path, State};

use self::prepare::Ready;
use self::side_rows::SideRows;
use super::super::AppState;
use super::super::embeds;
use super::super::error::ApiError;
use super::super::extract::{AuthedLimited, Json, WRITE};
use super::super::in_process::{FromInside, SentAs};
use super::super::post_commit::after_commit;
use super::message_requests::SendRequest;
use super::{
    AttachmentDto, MessageDto, message_commands, message_forwards, message_layouts,
    message_mentions, message_press, parse_uuid,
};
use crate::hub::CreatedLookups;
use crate::ids::{ChannelId, UserId};
use crate::message_stored::{Reach, Shown, announce};
use crate::store::{NewMessage, SendRules, Sent, ToDiscord, Wake};

mod prepare;
mod side_rows;

/// Who sends to where, the same at every step.
struct Sender<'a> {
    state: &'a AppState,
    user: UserId,
    channel: ChannelId,
    inside: &'a FromInside,
    sent_as: &'a SentAs,
}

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
/// `channel_slow_mode::enforce_slow_mode`): a retry of a send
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
    let sender = Sender {
        state: &state,
        user: ctx.user_id,
        channel: ChannelId(parse_uuid(&channel_id)?),
        inside: &inside,
        sent_as: &sent_as
            .map(|Extension(sent_as)| sent_as)
            .unwrap_or_default(),
    };
    let mut ready = prepare::ready(&sender, req).await?;
    // After the hooks, so that what they changed is also what the bot is given.
    if ready.maybe_command {
        let place = (sender.user, sender.channel, ready.id);
        let window = ready.slow_mode_window_ms;
        let taken = message_commands::run(&state, place, &ready.content, window);
        if let Some(taken) = taken.await? {
            return Ok(Json(taken));
        }
    }
    let sent = store(&sender, &mut ready).await?;
    // Before anything else is awaited, or it would undo a "mark as unread" made meanwhile.
    crate::read_announce::announce_author_read(&state.hub, sender.user, &sent);
    if let Some(removed) = MessageDto::of_removed(&state.store, &sent).await? {
        return Ok(Json(removed));
    }
    let rows = side_rows::keep(&sender, &mut ready, &sent).await;
    let reach = reach(&sender, &ready, &sent).await;
    // A person's retry repairs what its first attempt failed to store; a bot's may ask for another `silent`, so the first wins.
    if sent.fresh || !after_commit("asking who sent it", state.store.is_bot(sender.user).await) {
        let stored = message_mentions::resolve_and_store(&state, &sent.message, &reach).await;
        after_commit("its mentions", stored);
    }
    if sent.fresh {
        tell(&sender, &sent, &rows, (ready.silent, reach)).await;
    }
    let answer = answer(&sender, sent, rows, &mut ready);
    if let Some(press) = &ready.press {
        message_press::settle(&state, press).await;
    }
    Ok(Json(answer))
}

/// Stores the message and the push it owes, in one transaction.
async fn store(sender: &Sender<'_>, ready: &mut Ready) -> Result<Sent, ApiError> {
    let state = sender.state;
    let wake = Wake {
        mention_reply: ready.mention_reply,
        mention_only: ready.silent.then(Vec::new),
        ..Wake::by(sender.user)
    };
    let written = (sender.channel, ready.content.as_str());
    let presence = state.hub.presence();
    let wake = state.push.owed(wake, written, (&state.store, &presence));
    let rules = SendRules {
        slow_mode_window_ms: ready.slow_mode_window_ms,
        read_by_author: true,
        hides_previews: sender.sent_as.hides_previews,
        to_discord: ready.to_discord.then_some(ToDiscord {
            pings: ready.mention_reply,
        }),
        wake: wake.await,
    };
    let message = NewMessage {
        channel_id: sender.channel,
        author_id: sender.user,
        id: ready.id,
        content: &ready.content,
        attachment_ids: &ready.files.ids,
        spoiler_ids: &ready.files.spoilers,
        reply_to_id: ready.reply_to,
        forward: ready.forward.take(),
    };
    Ok(state.store.send_message_with(message, rules).await?)
}

async fn reach(sender: &Sender<'_>, ready: &Ready, sent: &Sent) -> Reach {
    let (state, channel, user) = (sender.state, sender.channel, sender.user);
    let reply_ping = match sent.message.reply_to_id.filter(|_| ready.mention_reply) {
        Some(parent) => after_commit(
            "its reply ping",
            message_mentions::reply_ping_target(state, channel, user, parent).await,
        ),
        None => None,
    };
    Reach {
        reply_ping,
        only: ready.silent.then(Vec::new),
        ..Reach::of(user)
    }
}

/// The live frame, the push and the reply count of a new message.
async fn tell(sender: &Sender<'_>, sent: &Sent, rows: &SideRows, (silent, reach): (bool, Reach)) {
    let (state, hides_previews) = (sender.state, sender.sent_as.hides_previews);
    let lookups = match rows.is_plain {
        true => CreatedLookups::of_plain(hides_previews),
        false => CreatedLookups::of_new(hides_previews),
    };
    let shown = Shown {
        attachments: rows.attachments.clone(),
        forwarded: rows.forwarded.clone(),
        embeds: rows.embeds.clone(),
        components: rows.components.clone(),
        lookups: lookups.silenced(silent),
        ..Shown::default()
    };
    let told = (&state.store, &state.hub, &state.push);
    announce(told, sent.message.clone(), shown, reach).await;
}

fn answer(sender: &Sender<'_>, sent: Sent, rows: SideRows, ready: &mut Ready) -> MessageDto {
    let previews = &sender.state.link_previews;
    let picture = ready.look.picture.take();
    let mut dto: MessageDto = sent.message.into();
    let attachments = rows.attachments.into_iter();
    dto.attachments = attachments.map(AttachmentDto::from).collect();
    let forwarded = rows.forwarded;
    dto.forwarded = forwarded.map(|one| message_forwards::ForwardedDto::new(previews, one));
    dto.embeds = embeds::dtos_from_stored(previews, rows.embeds);
    dto.components = rows.components;
    dto.webhook_username = rows.name;
    dto.webhook_avatar_token = picture.and_then(|url| previews.embed_image_token(&url));
    dto.link_previews_removed = sender.sent_as.hides_previews;
    dto.silent = ready.silent;
    dto.repost_of_author_id = ready.repost_author.map(|author| author.to_string());
    let layout = rows.layout;
    dto.layout = layout.map(|layout| message_layouts::dtos(previews, layout));
    dto.synced_as(rows.on_discord);
    dto
}
