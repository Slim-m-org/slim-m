// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Resolving and persisting one message's mention set - the HTTP-layer glue
//! between [`crate::mentions::mentioned_viewers`] and
//! [`crate::store::Store::set_message_mentions`], shared by
//! `messages::send`, `messages::edit` and `polls::create` so a fresh send, a
//! content-changing edit and a poll's caption all resolve mentions the same
//! way instead of three near-identical inline blocks.

use std::collections::HashSet;

use super::super::AppState;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::message_stored::Reach;
use crate::push::recipients::directly_named;
use crate::store::Message;

/// Resolves who `message` mentions and stores the result, replacing whatever was there
/// before. Called before the message is announced, so a connection the
/// live frame reaches can already answer `is_mentioned` for it; see
/// `store::message_mentions` and `http::ws::message_frames`.
///
/// Whom it pings as a reply (see [`reply_ping_target`]) joins the mention set like a written `@name`.
pub(crate) async fn resolve_and_store(
    state: &AppState,
    message: &Message,
    reach: &Reach,
) -> anyhow::Result<()> {
    let (channel_id, content, author) = (message.channel_id, &message.content, reach.author);
    let mut mentioned = crate::mentions::mentioned_viewers_under(
        &state.store,
        channel_id,
        (author, reach.mass_authority),
        content,
        &state.hub.presence(),
    )
    .await?;
    if let Some(pinged) = reach.reply_ping
        && !mentioned.contains(&pinged)
    {
        mentioned.push(pinged);
    }
    for user in &reach.named {
        if *user != author && !mentioned.contains(user) {
            mentioned.push(*user);
        }
    }
    for user in
        crate::mentions::thread_participants_reached(&state.store, channel_id, author).await?
    {
        if !mentioned.contains(&user) {
            mentioned.push(user);
        }
    }
    crate::mentions::drop_blockers(&state.store, author, &mut mentioned).await?;
    let written = directly_named(content);
    let mut direct = state.store.user_ids_for_usernames(&written).await?;
    for user in &reach.named {
        if !direct.contains(user) {
            direct.push(*user);
        }
    }
    if let Some(only) = &reach.only {
        mentioned.retain(|user| only.contains(user));
        direct.retain(|user| only.contains(user));
    }
    crate::mentions::drop_blockers(&state.store, author, &mut direct).await?;
    state
        .store
        .set_message_mentions(message.id, &mentioned, reach.reply_ping, &direct)
        .await
}

/// Who a reply to `reply_to_id` pings, Discord style: that message's author,
/// unless it is the sender, a webhook, a deleted account, or someone who can
/// no longer see `channel_id`.
pub(crate) async fn reply_ping_target(
    state: &AppState,
    channel_id: ChannelId,
    sender: UserId,
    reply_to_id: MessageId,
) -> anyhow::Result<Option<UserId>> {
    let candidate = state.store.reply_ping_candidate(reply_to_id).await?;
    pingable(state, channel_id, sender, candidate).await
}

/// [`resolve_and_store`] for an edited message, keeping the reply ping its send stored. An edit adds
/// only whom its new words name: whoever the message reached without mentioning them, as a silent
/// one does, stays unmentioned. A failure at any step leaves the previous mention set untouched.
pub(crate) async fn refresh_after_edit(
    state: &AppState,
    channel_id: ChannelId,
    author: UserId,
    before: &str,
    message: &Message,
) -> anyhow::Result<()> {
    let reply_ping = kept_reply_ping(state, channel_id, author, message.id).await?;
    let mut may: HashSet<UserId> = state.store.mentioned_user_ids(message.id).await?;
    let named = async |text: &str| {
        let presence = state.hub.presence();
        crate::mentions::mentioned_viewers(&state.store, channel_id, author, text, &presence).await
    };
    let mut added = named(&message.content).await?;
    added.retain(|user| !may.contains(user));
    if !added.is_empty() {
        let already = named(before).await?;
        // By name, since a role or `@everyone` may reach somebody today whom the old words did not.
        let old = directly_named(before);
        let mut new = directly_named(&message.content);
        new.retain(|name| !old.contains(name));
        let new = state.store.user_ids_for_usernames(&new).await?;
        added.retain(|user| !already.contains(user) || new.contains(user));
        may.extend(added);
    }
    let reach = Reach {
        reply_ping,
        only: Some(may.into_iter().collect()),
        ..Reach::of(author)
    };
    resolve_and_store(state, message, &reach).await
}

/// The ping an edit of `message_id` keeps: the one its send stored, if that
/// person can still see the channel.
async fn kept_reply_ping(
    state: &AppState,
    channel_id: ChannelId,
    sender: UserId,
    message_id: MessageId,
) -> anyhow::Result<Option<UserId>> {
    let pinged = state.store.reply_pinged(message_id).await?;
    pingable(state, channel_id, sender, pinged).await
}

async fn pingable(
    state: &AppState,
    channel_id: ChannelId,
    sender: UserId,
    candidate: Option<UserId>,
) -> anyhow::Result<Option<UserId>> {
    let Some(user) = candidate.filter(|user| *user != sender) else {
        return Ok(None);
    };
    let viewers = state.store.viewers_among(channel_id, &[user]).await?;
    Ok(viewers.contains(&user).then_some(user))
}
