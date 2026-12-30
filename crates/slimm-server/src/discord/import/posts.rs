// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Messages Discord does not have but slim-m needs: a thread here hangs off a
//! message, so a forum post and a thread that lost its first message get one.

use std::collections::HashMap;

use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound_space::Channel;
use uuid::Uuid;

use super::job::{Job, Stop, note};
use super::layout::chosen;
use super::people::unnamed;
use super::walk::Trouble;
use crate::ids::{ChannelId, UserId};
use crate::store::discord_import::{
    ChannelRow, ChannelState, FIRST_LIVE_SEQ, PlacedMessage, written_at,
};

/// An id nothing of Discord can have, for something made here because of `of`.
pub(super) fn made_up_id(job: &Job, kind: Kind, of: Snowflake) -> Uuid {
    let mut key = job.key;
    key[0] ^= 0xff;
    of.imported_uuid(kind, &key)
}

/// One message per post, newest first, titled like the post.
pub(super) async fn of_forum(job: &Job, forum: &ChannelRow) -> Result<(), Trouble> {
    let raw = job.state.store.discord_channel_raw(forum.snowflake).await?;
    let offered = raw
        .as_ref()
        .and_then(Channel::read)
        .map(|c| c.offered_tags)
        .unwrap_or_default();
    place(job, forum, |thread| {
        let tags: Vec<_> = thread
            .tags
            .iter()
            .filter_map(|tag| offered.iter().find(|(id, _)| id == tag))
            .map(|(_, name)| name.as_str())
            .collect();
        let title = format!("**{}**", thread.name.replace('*', "\\*"));
        if tags.is_empty() {
            title
        } else {
            format!("{title}\n{}", tags.join(", "))
        }
    })
    .await
}

/// Threads that were opened after their channel had been read, now that everything is here.
/// People may have the channel open, so each is announced.
pub(super) async fn of_late_threads(job: &Job) -> Result<(), Stop> {
    let store = &job.state.store;
    let guild = job.guild_column();
    let waiting: HashMap<_, _> = store
        .discord_channels_with_hidden_threads(guild)
        .await?
        .into_iter()
        .collect();
    let mut parents = store.discord_channels(guild).await?;
    parents.retain(|c| {
        let was_read = matches!(c.state, ChannelState::Checking | ChannelState::Done);
        was_read && waiting.contains_key(&c.snowflake)
    });
    for parent in parents {
        let head = parent.snowflake;
        if chosen(job, head) && !job.is_closed(head) {
            show_loose_threads(job, &parent).await?;
        }
    }
    Ok(())
}

/// Hangs every thread of a channel that is out of sight off a message, and tells of it.
pub(super) async fn show_loose_threads(job: &Job, parent: &ChannelRow) -> Result<(), Trouble> {
    let store = &job.state.store;
    let loose = store.loose_discord_threads(parent.snowflake).await?;
    match parent.is_forum() {
        true => of_forum(job, parent).await?,
        false => of_loose_threads(job, parent).await?,
    }
    for thread in loose {
        let id = ChannelId(thread.imported_uuid(Kind::Channel, &job.key));
        job.state.hub.wait_for_publish_headroom().await;
        crate::thread_events::notify_reply(store, &job.state.hub, id).await;
    }
    Ok(())
}

/// Says in the report which channels have threads that nobody sees.
pub(super) async fn note_hidden(job: &Job) -> anyhow::Result<()> {
    let store = &job.state.store;
    let guild = job.guild_column();
    let hidden = store.discord_channels_with_hidden_threads(guild).await?;
    if hidden.is_empty() {
        return Ok(());
    }
    let names: HashMap<_, _> = store
        .discord_channels(guild)
        .await?
        .into_iter()
        .map(|c| (c.snowflake, c.name))
        .collect();
    for (parent, count) in hidden {
        let name = names.get(&parent).map_or("", String::as_str);
        let detail = format!("{count} threads are copied, but nobody sees them");
        job.note("thread_hidden", name, &detail).await?;
    }
    Ok(())
}

/// Threads nobody's message carries: started on their own, or their message was deleted.
pub(super) async fn of_loose_threads(job: &Job, channel: &ChannelRow) -> Result<(), Trouble> {
    place(job, channel, |thread| {
        format!("*started a thread: {}*", thread.name)
    })
    .await
}

async fn place(
    job: &Job,
    parent: &ChannelRow,
    words: impl Fn(&Channel) -> String,
) -> Result<(), Trouble> {
    let store = &job.state.store;
    let Some(channel_id) = parent.channel_id else {
        return Ok(());
    };
    let place = (parent.snowflake, channel_id);
    for thread in store.loose_discord_threads(parent.snowflake).await? {
        let first = thread.imported_uuid(Kind::Message, &job.key);
        if store
            .attach_discord_thread(channel_id, thread, first)
            .await?
        {
            continue;
        }
        let raw = store.discord_channel_raw(thread).await?;
        let Some(about) = raw.as_ref().and_then(Channel::read) else {
            continue;
        };
        let message = PlacedMessage {
            id: made_up_id(job, Kind::Message, thread),
            author: about.owner,
            content: words(&about),
            created_at: written_at(thread),
            thread: Some(thread),
            ..PlacedMessage::default()
        };
        let _turn = job.writing.lock().await;
        let author = author(job, about.owner).await?;
        let (below, above) = store
            .discord_neighbours(channel_id, message.created_at)
            .await?;
        let made = [(message, author)];
        let is_after_all = above.is_none() && below.is_some_and(|low| low >= FIRST_LIVE_SEQ);
        let mut placed = 0;
        if !is_after_all {
            let hole = (below, above.unwrap_or(FIRST_LIVE_SEQ));
            placed = store
                .fill_discord_hole(&job.key, place, hole, &made)
                .await?;
        }
        // Between two messages of slim-m there is no number left, so it goes after them.
        if placed == 0 {
            placed = store
                .append_discord_messages(&job.key, place, &made, None)
                .await?;
        }
        if placed == 0 {
            let missing = note(
                "thread_unplaced",
                &about.name,
                "there was no room for the message it hangs off",
            );
            store.note_discord_import(job.id, &[missing]).await?;
        }
    }
    Ok(())
}

/// The account of whoever started a thread, made up if nothing else of theirs came yet.
async fn author(job: &Job, owner: Option<Snowflake>) -> anyhow::Result<Option<UserId>> {
    let Some(owner) = owner else { return Ok(None) };
    let known = {
        let book = job.book.read().expect("nothing panics under this lock");
        if book.is_blocked(owner) {
            return Ok(None);
        }
        book.accounts.get(&owner).copied()
    };
    if known.is_some() {
        return Ok(known);
    }
    // Not remembered in the book: the first message of theirs brings their name.
    let saved = job
        .state
        .store
        .save_imported_people(job.server(), &[unnamed(job.origin, owner)])
        .await?;
    Ok(saved.first().map(|(_, account)| *account))
}
