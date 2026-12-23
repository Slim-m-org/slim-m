// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Private threads: which of them there is a place for, and who is in each. They are private
//! threads here too, so only their members see them and whoever manages channels there.

use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use std::time::Duration;

use futures_util::{StreamExt, TryStreamExt};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound;
use slimm_discord::inbound_space::Channel;
use slimm_discord::time;
use slimm_discord_reader::{ReadError, Source};
use tokio::time::Instant;

use super::job::{Job, Stop, note};
use super::layout::chosen;
use crate::discord::channel_extras::{ChannelExtras, ThreadExtra};
use crate::hub::Event;
use crate::store::Store;
use crate::store::discord_import::{CopiedPrivate, NewPrivate, Note};

/// A Space holds 5000 private threads. The rest stays free, or nobody could start one after a copy.
const MOST: i64 = 4000;
/// Members in one answer.
const PAGE: usize = 100;
const AT_ONCE: usize = 16;
const COPIED_BEFORE: &str = "private threads copied before";
const NEW: &str = "new private threads";
const COUNT_WITHIN: Duration = Duration::from_secs(10);

/// How many private threads of a server have a place here, with those that are here already.
pub(super) async fn places(store: &Store, guild: Option<i64>) -> anyhow::Result<i64> {
    let (copied, others) = store.count_private_threads(guild).await?;
    Ok((MOST - others).max(copied))
}

/// The private threads that stay on Discord: all when they are not wanted, else those for which
/// there is no place, which are the ones that rested longest. One that is here already stays here.
pub(super) async fn left_out(job: &Job, threads: &[Channel]) -> anyhow::Result<HashSet<Snowflake>> {
    let wanted = |thread: &&Channel| {
        thread.is_private && thread.parent.is_some_and(|parent| chosen(job, parent))
    };
    let here = |thread: &Channel| thread.id.imported_uuid(Kind::Channel, &job.key);
    let mut threads: Vec<&Channel> = threads.iter().filter(wanted).collect();
    if threads.is_empty() {
        return Ok(HashSet::new());
    }
    let ids: Vec<_> = threads.iter().map(|thread| here(thread)).collect();
    let (known, all) = job.state.store.private_threads_here(&ids).await?;
    threads.retain(|thread| !known.contains(&here(thread)));
    threads.sort_by_key(|thread| {
        let last = thread.last_message.unwrap_or(thread.id);
        (thread.is_archived, std::cmp::Reverse(last))
    });
    let free = match job.options.private_threads {
        true => (MOST - all).max(0) as usize,
        false => 0,
    };
    Ok(threads.iter().skip(free).map(|thread| thread.id).collect())
}

/// Says in the report how many of a channel's private threads stayed on Discord, and why.
pub(super) fn note_left_out(job: &Job, channel: &str, count: usize) -> Note {
    let why = match job.options.private_threads {
        true => format!(
            "private threads are not copied: a copy brings at most {MOST}, and these rested longest"
        ),
        false => "private threads are not copied, as was chosen".to_owned(),
    };
    Note {
        count: count as i64,
        ..note("private_threads_left_out", channel, &why)
    }
}

pub(super) fn of(job: &Job, thread: &Channel) -> Option<NewPrivate> {
    let under = thread.parent.filter(|_| thread.is_private)?;
    let put_away = thread.archived_at.as_deref().and_then(time::parse);
    let extras = ChannelExtras {
        thread: put_away
            .filter(|_| thread.is_archived)
            .map(|at| ThreadExtra {
                archived_at: Some(at),
                ..ThreadExtra::default()
            }),
        ..ChannelExtras::default()
    };
    Some(NewPrivate {
        under: under.imported_uuid(Kind::Channel, &job.key),
        invitable: thread.is_invitable,
        is_locked: thread.is_locked,
        extras: extras.write(),
    })
}

/// Lets the members of every private thread into it, and takes out who is not in it any more. It
/// comes before anything is read, because what is said now is not for those who are out.
pub(super) async fn members(job: &Job) -> Result<(), Stop> {
    let store = &job.state.store;
    let mut threads = store.copied_private_threads(job.guild_column()).await?;
    threads.retain(|t| chosen(job, t.parent) && !job.is_closed(t.parent));
    let unknown = futures_util::stream::iter(threads)
        .map(|thread| of_one(job, thread))
        .buffer_unordered(AT_ONCE);
    let unknown: Vec<Option<&'static str>> = unknown.try_collect().await?;
    for what in [COPIED_BEFORE, NEW] {
        let count = unknown.iter().filter(|found| **found == Some(what)).count() as i64;
        let detail = match what {
            COPIED_BEFORE => "got nothing new, because Discord does not say who is in them now",
            _ => {
                "are only seen by whoever manages channels, because Discord does not say who is in them"
            }
        };
        if count > 0 {
            let note = note("thread_members", what, detail);
            let notes = [Note { count, ..note }];
            store.note_discord_import(job.id, &notes).await?;
        }
    }
    Ok(())
}

/// What kind of thread it is when Discord does not say who is in it.
async fn of_one(job: &Job, thread: CopiedPrivate) -> Result<Option<&'static str>, Stop> {
    let store = &job.state.store;
    let mut people = Vec::new();
    let mut after = 0;
    loop {
        let ask = || job.source.thread_members(thread.snowflake.0, after);
        let page = match job.patiently(ask).await {
            Ok(page) => page,
            // Its own walk finds out that it is gone.
            Err(ReadError::NotFound) => return Ok(None),
            Err(ReadError::Forbidden | ReadError::Refused { .. }) => {
                return Ok(Some(unknown(job, &thread).await?));
            }
            Err(err) => return Err(err.into()),
        };
        let read = page.iter().filter_map(|member| {
            let joined = member["join_timestamp"].as_str().and_then(time::parse);
            Some((inbound::id(&member["user_id"])?, joined.unwrap_or(0)))
        });
        people.extend(read);
        let last = people.iter().map(|(id, _)| id.0).max().unwrap_or(after);
        if page.len() < PAGE || last == after {
            break;
        }
        after = last;
    }
    let concerned = store
        .members_a_thread_concerns(thread.snowflake, &people)
        .await?;
    let saw = store.viewers_among(thread.channel_id, &concerned).await?;
    let mut moved = {
        let _turn = job.writing.lock().await;
        store.follow_discord_thread(&thread, &people).await?
    };
    job.unlisted
        .write()
        .expect("nothing panics under this lock")
        .remove(&thread.snowflake);
    // Nobody is behind a copied account, and there can be thousands.
    moved.added.retain(|user| concerned.contains(user));
    moved.removed.retain(|user| concerned.contains(user));
    if moved.added.is_empty() && moved.removed.is_empty() {
        return Ok(None);
    }
    let channel_id = thread.channel_id;
    let members = |added, removed| Event::ThreadMembersChanged {
        channel_id,
        added,
        removed,
    };
    let hub = &job.state.hub;
    hub.wait_for_publish_headroom().await;
    // Whoever is taken out has to hear of it while they still know the thread.
    if !moved.removed.is_empty() {
        hub.publish(members(Vec::new(), moved.removed));
    }
    hub.publish(Event::OverwriteChanged {
        channel_id,
        previously_visible_to: Arc::new(saw),
    });
    if !moved.added.is_empty() {
        hub.publish(members(moved.added, Vec::new()));
    }
    Ok(None)
}

/// Without the list nobody is let in, and where somebody was before nothing new is copied:
/// they may have been taken out since.
async fn unknown(job: &Job, thread: &CopiedPrivate) -> anyhow::Result<&'static str> {
    let store = &job.state.store;
    if !store.has_discord_thread_members(thread.snowflake).await? {
        return Ok(NEW);
    }
    let mut unlisted = job
        .unlisted
        .write()
        .expect("nothing panics under this lock");
    unlisted.insert(thread.snowflake);
    Ok(COPIED_BEFORE)
}

/// How many private threads each channel has, for those that are counted in time. Past the bound
/// nobody needs to know how many more.
pub(super) async fn counted(
    source: &Arc<dyn Source>,
    channels: &[Channel],
) -> HashMap<Snowflake, u64> {
    let until = Instant::now() + COUNT_WITHIN;
    let Ok(Ok(active)) = tokio::time::timeout_at(until, source.active_threads()).await else {
        return HashMap::new();
    };
    let mut open: HashMap<Snowflake, u64> = HashMap::new();
    for thread in active.iter().filter_map(Channel::read) {
        if let Some(parent) = thread.parent.filter(|_| thread.is_private) {
            *open.entry(parent).or_default() += 1;
        }
    }
    // Private threads exist in ordinary channels alone.
    let holders = channels.iter().filter(|channel| channel.kind == 0);
    let counts = holders.map(|channel| {
        let open = open.get(&channel.id).copied().unwrap_or(0);
        async move {
            let resting = tokio::time::timeout_at(until, archived(source, channel.id));
            Some((channel.id, open + resting.await.ok()??))
        }
    });
    let counts = futures_util::future::join_all(counts).await;
    counts.into_iter().flatten().collect()
}

async fn archived(source: &Arc<dyn Source>, channel: Snowflake) -> Option<u64> {
    let mut count = 0;
    let mut before = None;
    while count <= MOST as u64 {
        let page = source.archived_threads(channel.0, true, before.clone());
        let page = page.await.ok()?;
        count += page.threads.len() as u64;
        let last = page.threads.last().and_then(Channel::read);
        let last = last.and_then(|thread| thread.archived_at);
        if !page.has_more || last.is_none() || last == before {
            break;
        }
        before = last;
    }
    Some(count)
}
