// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Comparing with Discord without reading everything twice. Discord counts a channel
//! together with its threads, so that is what is compared; where the counts differ, the
//! stretch of time that holds the difference is halved until reading it again is cheap.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};

use slimm_discord::ids::Snowflake;
use slimm_discord_reader::ReadError;
use tokio::task::JoinSet;

use super::activity;
use super::check::{self, Missed, Repairs};
use super::gone;
use super::job::{Check, Job, Stop, note};
use super::walk::{Trouble, settle};
use crate::store::discord_import::{ChannelRow, ChannelState, Note, written_at};

/// From a moment until another, in milliseconds.
pub(super) type Span = (i64, i64);
pub(super) const EVERYTHING: Span = (0, i64::MAX);

/// Reading this many again costs about as much as asking for another count.
const CHEAP: i64 = 1000;
/// Discord counts about once a second for the whole server; past this, reading is faster.
const MOST_ASKED: usize = 200;
/// Discord's count runs about a minute late, and two clocks never quite agree.
pub(super) const TOO_FRESH_MS: i64 = 5 * 60 * 1000;
const AT_ONCE: usize = 16;
/// So many of the newest messages of a finished channel a quick copy reads again, for edits.
pub(super) const LATELY: i64 = 1000;

/// The channel a thread belongs to, or the channel itself.
pub(super) fn head_of(channel: &ChannelRow) -> Snowflake {
    channel
        .parent
        .filter(|_| channel.is_thread())
        .unwrap_or(channel.snowflake)
}

/// How many walks of each family still run; the last one to finish has it checked.
#[derive(Default)]
pub(super) struct Families(Mutex<HashMap<Snowflake, usize>>);

impl Families {
    pub fn begin(&self, channel: &ChannelRow) {
        let mut open = self.0.lock().expect("nothing panics under this lock");
        *open.entry(head_of(channel)).or_default() += 1;
    }

    /// Whether this was the last walk of its family.
    pub fn end(&self, channel: &ChannelRow) -> bool {
        let mut open = self.0.lock().expect("nothing panics under this lock");
        let Some(left) = open.get_mut(&head_of(channel)) else {
            return false;
        };
        *left -= 1;
        *left == 0
    }
}

/// Checks a channel and its threads once all of them are read, and calls them done.
pub(super) async fn check(job: &Arc<Job>, head: Snowflake) -> Result<(), Stop> {
    let store = &job.state.store;
    let family = store.discord_family(head).await?;
    let open: Vec<_> = family
        .iter()
        .filter(|c| c.state == ChannelState::Checking)
        .cloned()
        .collect();
    if open.is_empty() {
        return Ok(());
    }
    // The counts of a channel that was deleted here cannot tell: a deleted message holds its place.
    let is_back = open.iter().any(|c| c.revived_at.is_some());
    let is_later = open.iter().any(|c| c.reopened);
    let given_up: Vec<_> = open.iter().filter(|c| c.given_up).cloned().collect();
    read_again(job, given_up, vec![EVERYTHING]).await?;
    match job.options.check {
        _ if is_back => read_again(job, open, vec![EVERYTHING]).await?,
        Check::Off => {}
        Check::Full => read_again(job, open, vec![EVERYTHING]).await?,
        Check::Counts | Check::Quick => {
            let is_quick = job.options.check == Check::Quick;
            let is_later = is_later && is_quick;
            if !is_quick {
                let finished: Vec<_> = open.iter().filter(|c| c.reopened).cloned().collect();
                read_again(job, finished, vec![EVERYTHING]).await?;
            }
            let until = store.discord_channel_seen_at(head).await? - TOO_FRESH_MS;
            // Discord counts those as well, so its count cannot match and says nothing.
            let is_partly = store.leaves_threads_out(head).await?
                || family.iter().any(|c| job.is_closed(c.snowflake));
            let spans = match is_partly {
                true => {
                    let why = "some of its private threads are not here whole, and Discord counts them with it, so the counts were not compared";
                    job.note("not_compared", &family[0].name, why).await?;
                    Vec::new()
                }
                false => differing(job, head, until).await?,
            };
            if !spans.is_empty() || is_later {
                let differs = !spans.is_empty();
                let readable: Vec<_> = family
                    .iter()
                    .filter(|c| matches!(c.state, ChannelState::Checking | ChannelState::Done))
                    .cloned()
                    .collect();
                read_again(job, readable, spans).await?;
                if differs {
                    still_differs(job, &family[0], until).await?;
                }
            }
        }
    }
    {
        let _turn = job.writing.lock().await;
        store.finish_discord_family(head).await?;
    }
    Ok(activity::tell_channel(job, head).await?)
}

/// The first id of a millisecond.
pub(super) fn id_at(ms: i64) -> u64 {
    Snowflake::first_at(ms).0
}

/// Discord's own count, or none when it will not say.
async fn theirs(job: &Job, head: Snowflake, (from, until): Span) -> Result<Option<i64>, Stop> {
    let from = (from > 0).then(|| id_at(from));
    match job.source.count(head.0, (from, Some(id_at(until)))).await {
        Ok(count) => Ok(count.map(|n| n as i64)),
        Err(err @ (ReadError::Ended(_) | ReadError::Token)) => Err(err.into()),
        Err(_) => Ok(None),
    }
}

/// The stretches of time in which one side has more than the other.
async fn differing(job: &Job, head: Snowflake, until: i64) -> Result<Vec<Span>, Stop> {
    let store = &job.state.store;
    let whole = (0, until);
    let Some(there) = theirs(job, head, whole).await? else {
        return Ok(vec![EVERYTHING]);
    };
    let mut asked = 1;
    let mut found = Vec::new();
    let mut open = vec![(whole, there, store.count_discord_family(head, whole).await?)];
    while let Some((span, there, here)) = open.pop() {
        if there == here {
            continue;
        }
        let first = span.0.max(written_at(head));
        let middle = first + (span.1 - first) / 2;
        if there + here <= CHEAP || middle <= first || asked >= MOST_ASKED {
            found.push(span);
            continue;
        }
        let older = (span.0, middle);
        let Some(older_there) = theirs(job, head, older).await? else {
            found.push(span);
            continue;
        };
        asked += 1;
        let older_here = store.count_discord_family(head, older).await?;
        open.push((older, older_there, older_here));
        open.push(((middle, span.1), there - older_there, here - older_here));
    }
    Ok(found)
}

/// Every channel of these in its own task, a few at once, stretch after stretch.
async fn read_again(
    job: &Arc<Job>,
    mut channels: Vec<ChannelRow>,
    spans: Vec<Span>,
) -> Result<(), Stop> {
    channels.retain(|c| !c.is_forum() && c.channel_id.is_some() && !job.is_closed(c.snowflake));
    let spans = Arc::new(spans);
    let mut channels = channels.into_iter();
    let mut readers = JoinSet::new();
    loop {
        while readers.len() < AT_ONCE {
            let Some(channel) = channels.next() else {
                break;
            };
            readers.spawn(crate::blocking::boxed(stretches(
                job.clone(),
                channel,
                spans.clone(),
            )));
        }
        match readers.join_next().await {
            Some(done) => done.map_err(anyhow::Error::from)??,
            None => return Ok(()),
        }
    }
}

async fn stretches(job: Arc<Job>, channel: ChannelRow, spans: Arc<Vec<Span>>) -> Result<(), Stop> {
    let began = written_at(channel.snowflake);
    let mut repairs = Repairs::default();
    let mut result = Ok(());
    let mut missed = Missed::default();
    let mut spans = spans.to_vec();
    let store = &job.state.store;
    let is_everything = spans.contains(&EVERYTHING);
    if is_everything && store.is_discord_look_settled(channel.snowflake).await? {
        // The same copy read all of it before it was interrupted, or before it asked for counts.
        return Ok(());
    }
    if !is_everything
        || store
            .discord_second_look(channel.snowflake)
            .await?
            .is_none()
    {
        store.begin_reading_again(channel.snowflake).await?;
    }
    if channel.reopened
        && job.options.check == Check::Quick
        && let Some(id) = channel.channel_id
        && let Some(since) = store.time_of_last_messages(id, LATELY).await?
    {
        spans.push((since, EVERYTHING.1));
    }
    for span in &spans {
        let had_begun = began < span.1;
        if !had_begun || channel.top.is_some_and(|top| written_at(top) < span.0) {
            continue;
        }
        match check::read_again(&job, &channel, *span, &mut missed).await {
            Ok(more) => repairs.add(more),
            Err(trouble) => {
                result = Err(trouble);
                break;
            }
        }
    }
    // Half a reading is no ground to delete anything.
    if result.is_ok() {
        let Missed { gone, is_shown, .. } = missed;
        repairs.add(gone::remove(&job, &channel, gone, is_shown).await?);
        if is_everything && is_shown && channel.given_up {
            store.is_shown_again(channel.snowflake).await?;
        }
        result = after_repairs(&job, &channel, &repairs).await;
    }
    check::note(&job, &channel, repairs).await?;
    match result {
        Ok(()) => Ok(store.settle_discord_second_look(channel.snowflake).await?),
        Err(trouble) => settle(&job, &channel, Err(trouble)).await,
    }
}

/// What was read before the repairs and depends on them.
async fn after_repairs(job: &Job, channel: &ChannelRow, repairs: &Repairs) -> Result<(), Trouble> {
    if repairs.has_new() {
        super::walk::pins(job, channel).await?;
    }
    // The message a thread hung off may be among those that are gone.
    if repairs.has_fewer() {
        super::posts::show_loose_threads(job, channel).await?;
    }
    Ok(())
}

/// What no reading explains goes into the report.
async fn still_differs(job: &Job, head: &ChannelRow, until: i64) -> Result<(), Stop> {
    let whole = (0, until);
    let Some(there) = theirs(job, head.snowflake, whole).await? else {
        return Ok(());
    };
    let store = &job.state.store;
    let here = store.count_discord_family(head.snowflake, whole).await?;
    // More here than Discord counts is no loss.
    if there > here {
        let detail = format!(
            "Discord counts {there} with the threads, {here} are here; a second reading found no more"
        );
        let missing = Note {
            count: there - here,
            ..note("count", &head.name, &detail)
        };
        store.note_discord_import(job.id, &[missing]).await?;
    }
    Ok(())
}
