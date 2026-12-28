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
use crate::push::recipients::directly_named;

/// Resolves who `content` (written by `author_id` in `channel_id`) mentions
/// and stores the result against `message_id`, replacing whatever was there
/// before. Called before the caller's own `hub.publish`, so a connection the
/// live frame reaches can already answer `is_mentioned` for it; see
/// `store::message_mentions` and `http::ws::message_frames`.
///
/// `reply_ping` is the replied-to author a reply chose to ping (see
/// [`reply_ping_target`]); they join the mention set like a written `@name`.
pub(crate) async fn resolve_and_store(
    state: &AppState,
    channel_id: ChannelId,
    author_id: UserId,
    message_id: MessageId,
    content: &str,
    reply_ping: Option<UserId>,
) -> anyhow::Result<()> {
    let under = (author_id, Some(author_id));
    let pings = (reply_ping, &[][..]);
    resolve_and_store_under(state, channel_id, under, message_id, content, pings, None).await
}

/// [`resolve_and_store`] for text `author_id` did not write, where `mass_authority` decides how far
/// `@everyone`, `@here` and role mentions reach; `None` gives them none.
/// `pings` is the reply ping and the members the text named without a mention a reader could parse.
/// `only`, when set, narrows who may end up mentioned to those members; it never adds anyone.
pub(crate) async fn resolve_and_store_under(
    state: &AppState,
    channel_id: ChannelId,
    under: (UserId, Option<UserId>),
    message_id: MessageId,
    content: &str,
    (reply_ping, named): (Option<UserId>, &[UserId]),
    only: Option<&[UserId]>,
) -> anyhow::Result<()> {
    let mut mentioned = crate::mentions::mentioned_viewers_under(
        &state.store,
        channel_id,
        under,
        content,
        &state.hub.presence(),
    )
    .await?;
    if let Some(pinged) = reply_ping
        && !mentioned.contains(&pinged)
    {
        mentioned.push(pinged);
    }
    for user in named {
        if *user != under.0 && !mentioned.contains(user) {
            mentioned.push(*user);
        }
    }
    for user in
        crate::mentions::thread_participants_reached(&state.store, channel_id, under.0).await?
    {
        if !mentioned.contains(&user) {
            mentioned.push(user);
        }
    }
    crate::mentions::drop_blockers(&state.store, under.0, &mut mentioned).await?;
    let written = directly_named(content);
    let mut direct = state.store.user_ids_for_usernames(&written).await?;
    for user in named {
        if !direct.contains(user) {
            direct.push(*user);
        }
    }
    if let Some(only) = only {
        mentioned.retain(|user| only.contains(user));
        direct.retain(|user| only.contains(user));
    }
    crate::mentions::drop_blockers(&state.store, under.0, &mut direct).await?;
    state
        .store
        .set_message_mentions(message_id, &mentioned, reply_ping, &direct)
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
    message: &crate::store::Message,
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
    let may: Vec<UserId> = may.into_iter().collect();
    resolve_and_store_under(
        state,
        channel_id,
        (author, Some(author)),
        message.id,
        &message.content,
        (reply_ping, &[]),
        Some(&may),
    )
    .await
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
