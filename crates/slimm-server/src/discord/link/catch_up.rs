// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! After a gap Discord would not resume: every channel is read on from its last message.

use std::sync::Arc;
use std::sync::atomic::Ordering;

use futures_util::{StreamExt, TryStreamExt};
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound;
use slimm_discord_reader::{Cursor, Missed, ReadError};

use super::job::Job;
use super::world::World;
use super::{Trouble, compare, inbound as events, rights, server, threads};
use crate::arrange::Arrange as _;
use crate::store::discord_import::written_at;
use crate::store::discord_link::{LinkedChannel, Side};

pub(super) const PAGE: usize = 100;
const AT_ONCE: usize = 8;

/// Reads on in every channel, or in those where something was `missed`, oldest message first. New
/// events wait until this is done.
pub(super) async fn run(job: &Arc<Job>, missed: Option<&Missed>) -> Result<(), Trouble> {
    let store = &job.state.store;
    if !missed.is_some_and(|missed| is_in_messages_only(job, missed)) {
        let world = World::read(&*job.source).await?;
        *job.world.write().expect("nothing panics under this lock") = world;
        job.refused.forget();
        job.know_bot().await?;
        if !job.is_ending() {
            server_and_threads(job).await?;
        }
    }
    // Only deletes that were held back still cross.
    if job.is_ending() {
        return Ok(());
    }
    let mut channels = store.discord_link_channels().await?;
    let newest = |channel: &LinkedChannel| {
        let there = channel.snowflake?;
        missed?.channels.get(&there.0).copied()
    };
    if missed.is_some() {
        channels.retain(|channel| newest(channel).is_some());
    }
    job.to_read.store(channels.len(), Ordering::Relaxed);
    futures_util::stream::iter(channels)
        .map(|channel| async move {
            let newest = newest(&channel).flatten().map(Snowflake);
            let done = of_one(job, &channel, newest).await;
            job.to_read.fetch_sub(1, Ordering::Relaxed);
            done
        })
        .buffer_unordered(AT_ONCE)
        .try_collect::<Vec<()>>()
        .await?;
    Ok(())
}

/// Nothing about the server itself changed, and every channel that did is known.
fn is_in_messages_only(job: &Job, missed: &Missed) -> bool {
    let mut channels = missed.channels.keys();
    let is_known = |world: &World| channels.all(|id| world.channels.contains_key(&Snowflake(*id)));
    !missed.is_server && job.world(is_known)
}

async fn server_and_threads(job: &Arc<Job>) -> Result<(), Trouble> {
    server::settle_all(job).await?;
    rights::look_at_all(job).await?;
    let open: Vec<Snowflake> = job.world(|world| {
        let threads = world
            .channels
            .values()
            .filter(|channel| channel.is_thread());
        threads.map(|thread| thread.id).collect()
    });
    for thread in open {
        threads::here(job, thread).await?;
    }
    Ok(())
}

/// `newest` is a message that came since the list of channels was read, where one is known.
pub(super) async fn of_one(
    job: &Job,
    channel: &LinkedChannel,
    newest: Option<Snowflake>,
) -> Result<(), Trouble> {
    let Some(place) = channel.snowflake else {
        return Ok(());
    };
    let last = job.world(|world| world.channels.get(&place).map(|c| (c.last_message, c.kind)));
    // Archived threads are in no list; the slow look reads them.
    let Some((last, kind)) = last.filter(|(_, kind)| !matches!(kind, 4 | 15 | 16)) else {
        return Ok(());
    };
    tracing::debug!(channel = %place, kind, "reading what was missed");
    let read = async {
        if last.max(newest).is_some_and(|last| last > channel.read_to) {
            forward(job, channel, place).await?;
        }
        let newest = job.source.page(place.0, Cursor::Newest, u64::MAX).await?;
        let page = compare::Page {
            values: &newest,
            before: None,
            with_marks: true,
        };
        compare::stretch(job, channel, &page).await
    };
    match read.await {
        Err(Trouble::There(ReadError::Forbidden | ReadError::NotFound)) => Ok(()),
        other => other,
    }
}

async fn forward(job: &Job, channel: &LinkedChannel, place: Snowflake) -> Result<(), Trouble> {
    let mut after = channel.read_to;
    loop {
        let page = job.source.page(place.0, Cursor::After(after.0), u64::MAX);
        let mut page = page.await?;
        page.arrange_by_key(|value| inbound::id(&value["id"]));
        let of =
            |value: Option<&serde_json::Value>| value.and_then(|value| inbound::id(&value["id"]));
        let (Some(oldest), Some(newest)) = (of(page.first()), of(page.last())) else {
            return Ok(());
        };
        // Its rights were looked at since the list was read.
        let now = job.state.store.discord_link_channel(channel.id).await?;
        let now = now.unwrap_or_else(|| channel.clone());
        // While the way in is closed nothing is brought, and it is not brought later either.
        if rights::is_open_now(job, &now, Side::Discord).await? {
            // Said before the way in was opened, so it stays there.
            let is_new = |value: &serde_json::Value| {
                let at = inbound::id(&value["id"]).map(written_at);
                at.is_some_and(|at| at >= now.open_since)
            };
            let (new, old): (Vec<_>, Vec<_>) = page.iter().cloned().partition(is_new);
            // Written down, because a later link does not know when this one was opened.
            if let Some(last) = of(old.last()) {
                let store = &job.state.store;
                store
                    .withhold_discord_stretch(channel.id, (oldest, last))
                    .await?;
            }
            events::create(job, &now, &new).await?;
            job.state
                .store
                .discord_link_read_to(channel.id, newest)
                .await?;
        } else {
            let store = &job.state.store;
            store
                .withhold_discord_stretch(channel.id, (oldest, newest))
                .await?;
        }
        if page.len() < PAGE {
            return Ok(());
        }
        after = newest;
    }
}
