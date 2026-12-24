// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who a message mentions, for anything that needs the answer outside of
//! push - today, the unread-mention badge `store::message_mentions`
//! persists.
//!
//! `push::recipients::resolved_mentions` already turns `@name`, `@[Role]`,
//! `@everyone` and `@here` into a set of account ids, gated the same way a
//! push wake already is (`MENTION_EVERYONE`, a role's `mentionable` flag).
//! That function's own candidate pool is push-registered accounts, the right
//! scope for "who to wake" but the wrong one for "who this message mentions
//! at all": an account with no device registered can still be mentioned.
//! [`mentioned_viewers`] calls the identical resolver against every live
//! account instead, so the two callers only ever disagree on scope, never on
//! what counts as a mention.

use std::collections::HashSet;

use crate::ids::{ChannelId, UserId};
use crate::presence::PresenceTracker;
use crate::push::recipients::{mention_kinds, resolved_mentions};
use crate::store::Store;

/// The accounts `content` (written by `author_id` in `channel_id`) mentions,
/// narrowed to whoever can actually view the channel - an account that
/// cannot see a channel can never see its rail entry either, so a mention
/// naming one is resolved away rather than stored as a mention nobody will
/// ever read as unread. The author never mentions themselves.
///
/// The whole channel audience is loaded only for `@everyone`, `@here` or a
/// role mention; a message naming people checks just those people, and one
/// mentioning nobody touches the store not at all.
pub async fn mentioned_viewers(
    store: &Store,
    channel_id: ChannelId,
    author_id: UserId,
    content: &str,
    presence: &PresenceTracker,
) -> anyhow::Result<Vec<UserId>> {
    mentioned_viewers_under(
        store,
        channel_id,
        (author_id, Some(author_id)),
        content,
        presence,
    )
    .await
}

/// [`mentioned_viewers`] for text `author_id` did not write: `mass_authority`, not the author,
/// decides how far `@everyone`, `@here` and role mentions reach, and `None` gives them none.
pub async fn mentioned_viewers_under(
    store: &Store,
    channel_id: ChannelId,
    (author_id, mass_authority): (UserId, Option<UserId>),
    content: &str,
    presence: &PresenceTracker,
) -> anyhow::Result<Vec<UserId>> {
    let kinds = mention_kinds(content);
    if !kinds.names && !kinds.mass_or_role {
        return Ok(Vec::new());
    }
    let audience = if kinds.mass_or_role {
        let mut candidates = store.all_live_user_ids().await?;
        candidates.retain(|id| *id != author_id);
        store.viewers_among(channel_id, &candidates).await?
    } else {
        Vec::new()
    };
    let mut mentioned: Vec<UserId> = resolved_mentions(
        store,
        channel_id,
        mass_authority,
        content,
        &audience,
        &|user_id| presence.is_connected(user_id),
    )
    .await?
    .into_iter()
    .filter(|id| *id != author_id)
    .collect();
    if kinds.mass_or_role {
        let audience: HashSet<UserId> = audience.into_iter().collect();
        mentioned.retain(|id| audience.contains(id));
    } else {
        mentioned = store.viewers_among(channel_id, &mentioned).await?;
    }
    drop_blockers(store, author_id, &mut mentioned).await?;
    Ok(mentioned)
}

/// Removes everyone who blocked `author_id`: a blocked author never lights a mention for them.
pub async fn drop_blockers(
    store: &Store,
    author_id: UserId,
    mentioned: &mut Vec<UserId>,
) -> anyhow::Result<()> {
    if mentioned.is_empty() {
        return Ok(());
    }
    let blockers: HashSet<UserId> = store.blockers_of(author_id).await?.into_iter().collect();
    mentioned.retain(|id| !blockers.contains(id));
    Ok(())
}

/// Who a reply by `author_id` in `channel_id` reaches because they started the thread or replied in it,
/// narrowed to those who can view it. Empty outside a thread; the author never counts.
pub async fn thread_participants_reached(
    store: &Store,
    channel_id: ChannelId,
    author_id: UserId,
) -> anyhow::Result<Vec<UserId>> {
    let Some(parent) = store.thread_parent(channel_id).await? else {
        return Ok(Vec::new());
    };
    let mut participants = store
        .thread_participants(channel_id, parent.parent_message_id)
        .await?;
    participants.remove(&author_id);
    let participants: Vec<UserId> = participants.into_iter().collect();
    store.viewers_among(channel_id, &participants).await
}
