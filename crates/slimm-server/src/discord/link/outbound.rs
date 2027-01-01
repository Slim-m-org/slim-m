// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! From here to Discord: one line for the words of each channel and one for its reactions and
//! pins. Nothing in a line overtakes what is before it.

use std::collections::HashSet;
use std::sync::Arc;
use std::time::Duration;

use slimm_discord_reader::ReadError;
use tokio::sync::broadcast::error::RecvError;
use tokio::task::JoinSet;

use super::job::Job;
use super::{Trouble, answers, marks, post};
use crate::admin_alerts::{AlertKind, Notifier};
use crate::hub::Event;
use crate::ids::ChannelId;
use crate::store::discord_link::{Line, Waiting};

/// Looked at even when nobody said that there is something new.
const LOOK_EVERY: Duration = Duration::from_secs(1);
/// Lines that move at once.
const LINES: usize = 64;
const FIRST_WAIT_MS: i64 = 1_000;
const LONGEST_WAIT_MS: i64 = 60_000;
/// What does not work this often is set aside, so that what comes after it can go.
const TRIES: i64 = 3;
/// The same when Discord gave no real answer, although it answers everything else.
const TRIES_WITHOUT_ANSWER: i64 = 10;
const ASIDE_FIRST_MS: i64 = 10 * 60 * 1000;
const ASIDE_LONGEST_MS: i64 = 24 * 60 * 60 * 1000;

/// What became of one row.
pub(super) enum Done {
    Told,
    /// Time passed, so it is looked at again before it goes.
    Again,
    /// It has to wait for something else first, which is not its fault.
    Wait,
    /// Somebody has to let it go, and nothing waits behind it.
    Park,
    /// Something is missing there, so trying again at once is of no use.
    Aside(&'static str),
}

/// Wakes the lines when something is said here, and the watch over rights when those move.
pub(super) async fn listen(job: Arc<Job>) {
    loop {
        let mut events = job.state.hub.subscribe();
        job.heard().start_over();
        // Something may have been said before the ear was open.
        job.news_here.notify_one();
        job.moved();
        loop {
            match events.recv().await {
                Ok(Event::Message(_)) => job.news_here.notify_one(),
                Ok(Event::ChannelCreated(channel, is_closed)) => {
                    job.heard().of(channel.id, !is_closed);
                    job.moved();
                }
                Ok(Event::ChannelUpdated(channel, is_closed)) => {
                    if is_closed {
                        job.heard().of(channel.id, false);
                        shut(&job, Some(channel.id)).await;
                    }
                    job.moved();
                }
                Ok(Event::OverwriteChanged { channel_id, .. }) => {
                    // It may have been closed for a moment that is over again.
                    job.heard().of(channel_id, false);
                    shut(&job, Some(channel_id)).await;
                    job.moved();
                }
                Ok(Event::CategoryChanged | Event::RoleChanged { .. }) => {
                    job.heard().doubt_all();
                    shut(&job, None).await;
                    job.moved();
                }
                Ok(Event::ChannelDeleted { channel_id }) => {
                    job.heard().forget(channel_id);
                    job.moved();
                }
                Ok(_) => {}
                Err(RecvError::Lagged(_)) => {
                    job.heard().start_over();
                    shut(&job, None).await;
                    job.news_here.notify_one();
                    job.moved();
                }
                Err(RecvError::Closed) => break,
            }
        }
    }
}

/// Channels that are still to be made on Discord and that not everybody can read any more. Said
/// at once: they may be open again before the watch over channels looks.
async fn shut(job: &Job, only: Option<ChannelId>) {
    let store = &job.state.store;
    let looked = async {
        for channel in store.discord_link_channels().await? {
            if channel.snowflake.is_none()
                && channel.parent.is_none()
                && !channel.is_shut
                && only.is_none_or(|only| only == channel.id)
                && store.channel_restricted(channel.id).await?
            {
                store.shut_expected_channel(channel.id).await?;
            }
        }
        anyhow::Ok(())
    };
    if let Err(err) = looked.await {
        tracing::error!(error = %err, "a closed channel could not be written down");
    }
}

pub(super) async fn run(job: Arc<Job>) -> Result<(), Trouble> {
    let mut busy: HashSet<(ChannelId, bool)> = HashSet::new();
    let mut lines = JoinSet::new();
    loop {
        // Without Discord's live line nobody here hears who may read there, or that it is over.
        let is_live = *job.live.borrow() && !job.source.is_silent();
        let due = match is_live {
            true => job.state.store.discord_outbox_due().await?,
            false => Vec::new(),
        };
        for line in due {
            if lines.len() < LINES && busy.insert(line) {
                let job = job.clone();
                lines.spawn(crate::blocking::boxed(async move {
                    (line, one_line(&job, line).await)
                }));
            }
        }
        tokio::select! {
            () = job.news_here.notified() => {}
            () = tokio::time::sleep(LOOK_EVERY) => {}
            Some(done) = lines.join_next() => {
                let (line, result) = done.map_err(anyhow::Error::from)?;
                busy.remove(&line);
                result?;
            }
        }
    }
}

async fn one_line(job: &Job, (channel, is_words): (ChannelId, bool)) -> Result<(), Trouble> {
    let store = &job.state.store;
    while let Some(waiting) = store.next_for_discord(channel, is_words).await? {
        let result = match is_words {
            true => post::words(job, channel, &waiting).await,
            false => marks::one(job, channel, &waiting).await,
        };
        match result {
            Ok(Done::Told) => {
                store.told_discord(&waiting).await?;
                store.set_discord_link_problem(channel, None).await?;
                if is_words && waiting.why.is_some() {
                    marks_again(job, &waiting).await?;
                }
            }
            Ok(Done::Again) => {}
            Ok(Done::Wait) => {
                store.wait_for_another(&waiting, FIRST_WAIT_MS).await?;
                return Ok(());
            }
            Ok(Done::Park) => store.park_for_discord(&waiting).await?,
            Ok(Done::Aside(why)) => set_aside(job, (channel, &waiting), why).await?,
            Err(Trouble::There(err @ (ReadError::Ended(_) | ReadError::Token))) => {
                return Err(err.into());
            }
            Err(trouble) => return failed(job, (channel, &waiting), trouble).await,
        }
    }
    Ok(())
}

/// Reactions and pins did not wait for words that were set aside.
async fn marks_again(job: &Job, waiting: &Waiting) -> anyhow::Result<()> {
    let store = &job.state.store;
    store
        .tell_discord(waiting.message, Line::Marks, false)
        .await?;
    if store.is_pinned(waiting.message).await? {
        store
            .tell_discord(waiting.message, Line::Pin, false)
            .await?;
    }
    Ok(())
}

/// Tried again later and later. Whoever runs the Space sees it in a list until it went.
async fn set_aside(
    job: &Job,
    (channel, waiting): (ChannelId, &Waiting),
    why: &str,
) -> anyhow::Result<()> {
    let store = &job.state.store;
    let turns = match waiting.why {
        Some(_) => (waiting.tries + 1 - TRIES).clamp(1, 10),
        None => 0,
    };
    let wait = (ASIDE_FIRST_MS << turns).min(ASIDE_LONGEST_MS);
    store.set_aside_for_discord(waiting, (why, wait)).await?;
    store.set_discord_link_problem(channel, Some(why)).await?;
    let detail = "Something did not get to Discord after several tries. The rest still syncs, and it is retried periodically. The list is in the sync settings.";
    Notifier::from_state(&job.state)
        .raise(AlertKind::DiscordLink, "set aside", detail)
        .await;
    Ok(())
}

/// Whether nobody should wait behind this one any longer.
async fn is_over(job: &Job, waiting: &Waiting, trouble: &Trouble) -> bool {
    let tries = waiting.tries + 1;
    match trouble {
        _ if waiting.why.is_some() => true,
        Trouble::There(ReadError::Unavailable(_)) => {
            tries >= TRIES_WITHOUT_ANSWER && job.source.confirm().await.is_ok()
        }
        _ => tries >= TRIES,
    }
}

async fn failed(
    job: &Job,
    (channel, waiting): (ChannelId, &Waiting),
    trouble: Trouble,
) -> Result<(), Trouble> {
    let store = &job.state.store;
    let why = match &trouble {
        Trouble::There(ReadError::Forbidden) => {
            "the bot needs Manage Webhooks, Manage Messages, Add Reactions and Pin Messages there"
                .to_owned()
        }
        other => other.to_string(),
    };
    tracing::warn!(
        why,
        tries = waiting.tries,
        "a message did not get to Discord"
    );
    let is_over = is_over(job, waiting, &trouble).await;
    if waiting.line == Line::Words
        && answers::gives_up(job, (channel, waiting), (&trouble, is_over)).await?
    {
        return Ok(());
    }
    if is_over {
        return Ok(set_aside(job, (channel, waiting), &why).await?);
    }
    store.set_discord_link_problem(channel, Some(&why)).await?;
    let wait = FIRST_WAIT_MS << waiting.tries.clamp(0, 6);
    let wait = wait.min(LONGEST_WAIT_MS);
    store.tell_discord_later(waiting, wait).await?;
    Ok(())
}
