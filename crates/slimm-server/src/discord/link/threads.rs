// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Threads and forum posts, which exist on one side first.

use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::reach::Readers;

use super::job::Job;
use super::{Trouble, arrive, rights, text};
use crate::ids::{ChannelId, MessageId};
use crate::store::OpenThreadError;
use crate::store::discord_link::{Arming, Base, Line, LinkedChannel, Look, Pair};
use crate::thread_events::notify_reply;

/// People invited to a private thread are nobody else's business.
const PRIVATE_THREAD: i64 = 12;

fn named(name: &str) -> Base {
    let look = Look {
        name: name.to_owned(),
        ..Look::default()
    };
    Base {
        there: look.clone(),
        here: look,
    }
}

/// The channel once it exists on Discord. `None` when something else has to go there first.
pub(super) async fn there(
    job: &Job,
    channel: LinkedChannel,
) -> Result<Option<LinkedChannel>, Trouble> {
    if channel.snowflake.is_some() {
        return Ok(Some(channel));
    }
    let store = &job.state.store;
    // A channel is made there by the watch over channels.
    let Some(parent) = channel.parent else {
        return Ok(None);
    };
    let _one = job.opening.lock().await;
    let from = store.thread_parent(channel.id).await?;
    let head = store.discord_link_channel(parent).await?;
    let head = head.and_then(|head| head.snowflake);
    let (Some(from), Some(head)) = (from, head) else {
        return Ok(None);
    };
    let first = from.parent_message_id;
    let on = match job.number_of(first) {
        Some(there) => Some((head, there)),
        None => {
            let pairs = store.discord_pairs(first).await?;
            let sent = pairs.into_iter().find(|pair| pair.part == 0);
            sent.filter(Pair::is_there)
                .and_then(|pair| Some((pair.place, pair.snowflake?)))
        }
    };
    let Some((place, message)) = on else {
        if store
            .is_waiting_for_discord(first, Line::Words)
            .await?
            .is_some()
        {
            return Ok(None);
        }
        // Its first message is not there and never will be.
        store.unlink_discord_channel(channel.id).await?;
        return Ok(None);
    };
    let name = match store.message(first).await? {
        Some(message) if !message.content.trim().is_empty() => text::excerpt(&message.content),
        _ => "Thread".to_owned(),
    };
    // A post in a forum is a thread already.
    let thread = match job.world(|world| world.is_forum(head)) {
        true => place,
        false => Snowflake(job.writer.thread_on(head.0, message.0, &name).await?),
    };
    store
        .pair_discord_channel(channel.id, thread, &named(&name))
        .await?;
    job.hand
        .know_channel(channel.id, (thread, head), Readers::default())
        .await?;
    Ok(store.discord_link_channel(channel.id).await?)
}

/// The thread here for one on Discord, opened when it is new. `None` when it is not linked.
pub(super) async fn here(job: &Job, thread: Snowflake) -> anyhow::Result<Option<LinkedChannel>> {
    let store = &job.state.store;
    if let Some(known) = job.channel(thread).await? {
        return Ok(Some(known));
    }
    let about = job.world(|world| world.channels.get(&thread).cloned());
    let about = about.filter(|about| about.is_thread() && about.kind != PRIVATE_THREAD);
    let Some((about, head)) = about.and_then(|about| about.parent.map(|head| (about, head))) else {
        return Ok(None);
    };
    let Some(parent) = job.channel(head).await? else {
        return Ok(None);
    };
    // Its name alone would tell what is spoken of.
    if !rights::may_be_named(job, &parent).await? {
        return Ok(None);
    }
    let _one = job.opening.lock().await;
    if let Some(known) = job.channel(thread).await? {
        return Ok(Some(known));
    }
    let base = named(&about.name);
    let ours = store.discord_pair_of(thread).await?;
    let first = ours
        .as_ref()
        .map_or_else(|| job.hand.message(thread), |pair| pair.message);
    if let Some(local) = open_here(job, (parent.id, first), ours.is_some()).await? {
        store.join_discord_thread(local, parent.id).await?;
        store.pair_discord_channel(local, thread, &base).await?;
        job.hand
            .know_channel(local, (thread, head), Readers::default())
            .await?;
        return store.discord_link_channel(local).await;
    }
    let guild = job.world(|world| world.guild.clone());
    let of: Vec<_> = job.world(|world| world.channels.get(&head).cloned().into_iter().collect());
    job.hand
        .place(&guild, &of, std::slice::from_ref(&about))
        .await?;
    job.hand.know_names(&guild, &[thread]);
    let id = ChannelId(thread.imported_uuid(Kind::Channel, job.hand.key()));
    let arming = Arming {
        id,
        snowflake: thread,
        parent: Some(parent.id),
        base,
    };
    store.arm_discord_channels(&[arming]).await?;
    // Until it hangs off a message nobody sees it, whatever comes between.
    job.leave_loose(head);
    if job.world(|world| world.is_forum(head)) {
        hang(job, head).await?;
    } else if store
        .attach_discord_thread(parent.id, thread, first.0)
        .await?
    {
        notify_reply(store, &job.state.hub, id).await;
    }
    // Else the line Discord writes about it may still come; after a moment one is made up.
    store.discord_link_channel(id).await
}

/// The thread somebody here opened on the same message, or one of its own for a message that
/// was written here.
async fn open_here(
    job: &Job,
    (parent, first): (ChannelId, MessageId),
    is_ours: bool,
) -> anyhow::Result<Option<ChannelId>> {
    let store = &job.state.store;
    let known = store.thread_summaries_for_messages(&[first]).await?;
    if let Some((_, summary)) = known.into_iter().next() {
        return Ok(Some(summary.channel_id));
    }
    if !is_ours {
        return Ok(None);
    }
    match store.open_thread(parent, first).await {
        Ok(opened) => {
            notify_reply(store, &job.state.hub, opened.channel.id).await;
            Ok(Some(opened.channel.id))
        }
        Err(OpenThreadError::Internal(err)) => Err(err),
        Err(_) => Ok(None),
    }
}

/// Threads that were left without a message when the process died.
pub(super) async fn find_loose(job: &Job) -> anyhow::Result<()> {
    let store = &job.state.store;
    let guild = job.guild().0 as i64;
    for (head, _) in store.discord_channels_with_hidden_threads(guild).await? {
        if job.channel(head).await?.is_some() && store.is_discord_channel_walked(head).await? {
            job.leave_loose(head);
        }
    }
    Ok(())
}

/// Threads whose first line did not come get one that says who opened them.
pub(super) async fn hang_loose(job: &Job) -> Result<(), Trouble> {
    let loose: Vec<Snowflake> = {
        let mut loose = job.loose.lock().expect("nothing panics under this lock");
        loose.drain().collect()
    };
    for head in loose {
        if let Err(err) = hang(job, head).await {
            job.leave_loose(head);
            return Err(err.into());
        }
    }
    Ok(())
}

async fn hang(job: &Job, head: Snowflake) -> anyhow::Result<()> {
    if let Some((channel, lines)) = job.hand.hang_threads(head).await? {
        for line in lines {
            arrive::announce(job, channel, line, &arrive::Pings::default()).await?;
        }
    }
    Ok(())
}
