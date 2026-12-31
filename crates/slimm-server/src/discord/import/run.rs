// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A copy from beginning to end. Every step can run again: it finds what is here
//! already, so a pause, a crash and a second copy all go on from the same place.

use std::collections::HashSet;
use std::sync::Arc;
use std::time::{Duration, Instant};

use slimm_discord::inbound;
use slimm_discord::inbound_space::Channel;
use slimm_discord_reader::{Cursor, ReadError};
use tokio::sync::watch;

use super::activity::{self, Kind};
use super::family::{TOO_FRESH_MS, head_of};
use super::job::{Job, Stop, note};
use super::layout::chosen;
use super::problem::{DISCORD_AWAY, DISK_FULL, Problem};
use super::structure::Listing;
use super::walk::{self, PAGE, Trouble};
use super::{
    expressions, files, gifs, gone, links, people, pictures, posts, privates, proof, report,
    rights, structure, topics, words,
};
use crate::hub::Event;
use crate::store::discord_import::{ChannelRow, ChannelState, Note, Phase};
use crate::store::now_ms;

/// How often the time spent is written down, from which the time left is worked out.
const CLOCK_EVERY: Duration = Duration::from_secs(5);
/// How often Discord is asked who owns the server now.
const CONFIRM_EVERY: Duration = Duration::from_secs(60);

const NO_LINE: &str =
    "Discord's live connection is down, so the server's owner could not stop the copy";
const KEPT: &str = "names, topics, the order of channels, permissions, roles and removed pins stay as they are here, because the owner may have changed them";
const NO_ROOM: &str = "this server's disk is nearly full";

/// An error of this server is tried again this often in a row, a little later each time.
const TRIES: u32 = 5;
/// Going on for this long makes the next error a new one.
const WENT_WELL: Duration = Duration::from_secs(10 * 60);

/// Goes on by itself after an error of this server, since every step can run again.
pub(super) async fn run(job: Arc<Job>) -> Result<(), Stop> {
    let mut failed = 0;
    loop {
        let began = Instant::now();
        let result = once(job.clone()).await;
        if !matches!(result, Err(Stop::Here)) {
            return result;
        }
        failed = if began.elapsed() < WENT_WELL {
            failed + 1
        } else {
            1
        };
        if failed == TRIES {
            return result;
        }
        tokio::time::sleep(Duration::from_secs(2) * failed).await;
    }
}

/// Runs until it is done, or until the agreement ends.
async fn once(job: Arc<Job>) -> Result<(), Stop> {
    job.source.confirm().await?;
    tokio::select! {
        done = steps(&job) => done,
        end = job.source.end() => Err(Stop::Ended(end)),
        stop = keep_watch(&job) => Err(stop),
    }
}

async fn keep_watch(job: &Job) -> Stop {
    let mut since = Instant::now();
    let mut confirmed = Instant::now();
    loop {
        tokio::time::sleep(CLOCK_EVERY).await;
        let ms = since.elapsed().as_millis() as i64;
        since = Instant::now();
        // Only the time left is worked out from it, so a busy moment is no reason to stop.
        if let Err(err) = job.state.store.add_discord_import_time(job.id, ms).await {
            tracing::warn!(error = %err, "the time a Discord import took was not written down");
        }
        // A later sweep removes what gets in before this is heard; the write itself asks again.
        if let Err(err) = people::refresh_blocked(job).await {
            tracing::warn!(error = %err, "a Discord import could not ask who wants to be left out");
        }
        // History alone can fill a disk, and then nobody here can write any more.
        if job.state.media.has_free_floor() && job.state.media.below_free_floor(0, 0) {
            return Stop::Later(Problem::new(DISK_FULL, NO_ROOM));
        }
        if job.source.is_silent() {
            return Stop::Later(Problem::new(DISCORD_AWAY, NO_LINE));
        }
        if confirmed.elapsed() < CONFIRM_EVERY {
            continue;
        }
        confirmed = Instant::now();
        // Out of reach is not a refusal; the walk itself waits and gives up in time.
        if let Err(err @ (ReadError::Ended(_) | ReadError::Token)) = job.source.confirm().await {
            return err.into();
        }
    }
}

async fn begins(job: &Job, phase: Phase) -> Result<(), Stop> {
    let store = &job.state.store;
    store.set_discord_import_phase(job.id, phase).await?;
    super::tell::open_apps(&job.state);
    Ok(())
}

async fn steps(job: &Arc<Job>) -> Result<(), Stop> {
    let store = &job.state.store;
    begins(job, Phase::Structure).await?;
    if job.options.identity {
        people::identity(job).await?;
    }
    if store.is_later_discord_copy(job.id).await? {
        job.note("kept_as_here", "a later copy", KEPT).await?;
    }
    note_findings(job).await?;
    let listing = structure::copy(job).await?;
    plan_anew(job).await;
    activity::tell(job, Kind::Structure).await?;
    store
        .begin_counting_discord_files(job.guild_column())
        .await?;
    begins(job, Phase::People).await?;
    people::copy(job).await?;
    activity::tell(job, Kind::People).await?;
    // Members' apps ask again whether there is an old account to claim.
    job.state.hub.publish(Event::SpaceSettingsChanged);
    privates::members(job).await?;
    people::emoji(job).await?;
    activity::tell(job, Kind::Emojis).await?;
    topics::name_people(job).await?;
    begins(job, Phase::History).await?;
    let (all_asked, last) = watch::channel(false);
    if job.options.files {
        gifs::of_earlier_messages(job).await?;
        links::of_earlier_messages(job).await?;
    }
    let texts = async {
        walk::copy(job).await?;
        plan_anew(job).await;
        begins(job, Phase::Finishing).await?;
        // What was made or said on Discord while the long walk went on.
        let listing = match job.source.is_live() {
            true => {
                let listing = structure::copy(job).await?;
                walk::copy(job).await?;
                listing
            }
            false => listing,
        };
        // As late as can be: whoever was taken out by now must not see what is read next.
        privates::members(job).await?;
        store.close_passed_over_channels(job.guild_column()).await?;
        posts::of_late_threads(job).await?;
        catch_up(job, listing).await?;
        proof::look(job).await?;
        structure::keep_the_rest(job).await?;
        all_asked.send(true).ok();
        Ok::<(), Stop>(())
    };
    let pictures = pictures::copy(job, last.clone());
    let files = async {
        if job.options.files {
            files::copy(job.clone(), last).await?;
            job.activity.files_are_here();
            Ok(())
        } else {
            Ok(())
        }
    };
    tokio::try_join!(texts, pictures, files)?;
    expressions::once_more(job).await?;
    super::emoji::after_a_copy(&job.state).await;
    super::sweep(&job.state).await?;
    gone::ask(job).await?;
    report::finish(job).await?;
    crate::smaller::begin_new_videos(&job.state).await;
    super::erase::forget_owners(&job.state).await;
    Ok(())
}

/// Statistics from when the Space was empty make SQLite scan what it should look up.
async fn plan_anew(job: &Job) {
    if let Err(err) = job.state.store.refresh_statistics_after_a_copy().await {
        tracing::warn!(error = %err, "refreshing the query statistics after a copy failed");
    }
}

/// What the source knows to stay behind goes into the report at once.
async fn note_findings(job: &Job) -> anyhow::Result<()> {
    let found = job.source.findings().into_iter();
    let found = found.map(|(kind, subject, detail, count)| Note {
        count,
        ..note(kind, subject, detail)
    });
    let notes: Vec<Note> = found.collect();
    job.state.store.note_discord_import(job.id, &notes).await
}

/// Messages newer than the walk's start, in channels where something new was said.
/// A thread that was archived since it was listed is in no list of open ones, so it is asked.
async fn catch_up(job: &Arc<Job>, listing: Listing) -> Result<(), Stop> {
    // A clock that runs ahead of Discord's must not make a message look older than this.
    let asked_at = now_ms() - TOO_FRESH_MS;
    let Listing {
        newest,
        open_threads,
    } = match job.source.is_live() {
        true => listed_again(job, listing).await?,
        // What was listed at the start still holds.
        false => Listing {
            open_threads: HashSet::new(),
            ..listing
        },
    };
    let mut complete = Vec::new();
    for channel in job.state.store.discord_channels(job.guild_column()).await? {
        let head = head_of(&channel);
        let is_closed = job.is_closed(head) || job.is_closed(channel.snowflake);
        if !chosen(job, head) || is_closed || channel.state != ChannelState::Done {
            continue;
        }
        let has_news = newest
            .get(&channel.snowflake)
            .is_some_and(|new| channel.top.is_none_or(|top| *new > top));
        let has_news = has_news || open_threads.contains(&channel.snowflake);
        if !has_news || channel.is_forum() {
            complete.push(channel.snowflake);
            continue;
        }
        let caught_up = async {
            newer(job, &channel).await?;
            // A new message can be pinned already, and is here only now.
            walk::pins(job, &channel).await
        };
        match caught_up.await {
            Ok(()) => complete.push(channel.snowflake),
            Err(Trouble::Read(ReadError::NotFound)) => {
                let store = &job.state.store;
                store
                    .set_discord_channel_state(channel.snowflake, ChannelState::Gone)
                    .await?;
            }
            Err(Trouble::Read(ReadError::Forbidden)) => {
                job.note("no_access", &channel.name, walk::MAY_NOT_READ)
                    .await?;
            }
            Err(trouble) => return Err(trouble.into()),
        }
    }
    let store = &job.state.store;
    store
        .discord_channels_are_complete(asked_at, &complete)
        .await?;
    Ok(())
}

/// The newest messages as they are now, and the threads that are in no list of open ones any more.
async fn listed_again(job: &Job, mut listing: Listing) -> Result<Listing, Stop> {
    let mut now = job.patiently(|| job.source.channels()).await?;
    now.extend(job.patiently(|| job.source.active_threads()).await?);
    for channel in now.iter().filter_map(Channel::read) {
        listing.open_threads.remove(&channel.id);
        let last = channel.last_message.map(|last| (channel.id, last));
        listing.newest.extend(last);
    }
    Ok(listing)
}

async fn newer(job: &Job, channel: &ChannelRow) -> Result<(), Trouble> {
    let Some(channel_id) = channel.channel_id else {
        return Ok(());
    };
    let id = channel.snowflake;
    let mut top = walk::newest_of(job, channel).await?;
    loop {
        let ask = || words::page(job, (id, Cursor::After(top.0)), u64::MAX);
        let mut page = ask().await?;
        if page.is_empty() {
            // One empty answer can be a mistake, and it would pass for "nothing new".
            page = ask().await?;
        }
        let Some(newest) = page.iter().filter_map(|m| inbound::id(&m["id"])).max() else {
            return rights::still_reads(job, channel, top).await;
        };
        // Something is shown there after all.
        job.state.store.is_not_gone(id).await?;
        let read = walk::read(job, &page);
        let _turn = job.writing.lock().await;
        let saved = job
            .state
            .store
            .save_imported_people(job.server(), &read.people)
            .await?;
        walk::remember(job, &read.people, &saved);
        let accounts = walk::accounts(job, &read.messages);
        let mut messages: Vec<_> = read
            .messages
            .into_iter()
            .map(|m| {
                let author = m.author.and_then(|id| accounts.get(&id).copied());
                (m, author)
            })
            .collect();
        messages.reverse();
        job.state
            .store
            .append_discord_messages(&job.key, (id, channel_id), &messages, Some(newest))
            .await?;
        job.new_files.notify_waiters();
        top = newest;
        if page.len() < PAGE {
            return Ok(());
        }
    }
}
