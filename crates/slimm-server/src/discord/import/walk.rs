// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The history of every channel: newest to oldest, one reader per channel, the
//! largest first. The next page is on its way while one is written.

use std::collections::HashMap;
use std::sync::Arc;

use serde_json::Value;
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound;
use slimm_discord_reader::{Cursor, ReadError};
use tokio::sync::Semaphore;
use tokio::task::JoinSet;

use super::family::{self, Families, head_of};
use super::job::{Job, Stop, tally};
use super::layout::chosen;
use super::map::{Mapped, map};
use super::posts;
use super::rights::{self, End};
use super::small;
use super::words;
use crate::arrange::Arrange as _;
use crate::ids::ChannelId;
use crate::store::discord_import::{
    ChannelRow, ChannelState, Note, Page, PersonRow, PlacedMessage, Uneven,
};

pub(super) const PAGE: usize = 100;
/// More than fit into Discord's fifty requests a second at one per channel.
const READERS: usize = 64;
/// Bounds how long sizes may be asked for before the walk begins.
const SIZES_WITHIN: std::time::Duration = std::time::Duration::from_secs(60);

/// Discord answers with nothing at all where only the second one is missing.
pub(super) const MAY_NOT_READ: &str = "the bot needs View Channel and Read Message History there";

/// Walks every channel that is not done, then stands still until all are.
pub(super) async fn copy(job: &Arc<Job>) -> Result<(), Stop> {
    let store = &job.state.store;
    // A slow count only makes the order worse, so it is not waited for.
    if let Ok(sizes) = tokio::time::timeout(SIZES_WITHIN, sizes(job)).await {
        sizes?;
    }
    let turns = Arc::new(Semaphore::new(READERS));
    let families = Arc::new(Families::default());
    let mut walks = JoinSet::new();
    let mut open = store.discord_channels(job.guild_column()).await?;
    open.retain(|channel| {
        let is_open = matches!(
            channel.state,
            ChannelState::Waiting | ChannelState::Reading | ChannelState::Checking
        );
        // An earlier copy may have begun one that is not wanted this time.
        let head = head_of(channel);
        is_open
            && channel.kind != 4
            && chosen(job, head)
            && !job.is_closed(head)
            && !job.is_closed(channel.snowflake)
    });
    open.iter().for_each(|channel| families.begin(channel));
    let (small, large) = small::apart(job, open);
    for some in groups(large, small) {
        // In order of size, so that the largest has begun before the smallest asks.
        let turn = loop {
            tokio::select! {
                turn = turns.clone().acquire_owned() => break turn.map_err(anyhow::Error::from)?,
                Some(done) = walks.join_next() => flat(done)?,
            }
        };
        let (job, families) = (job.clone(), families.clone());
        walks.spawn(crate::blocking::boxed(async move {
            let _turn = turn;
            match &some[..] {
                [channel] => one(&job, channel).await?,
                several => small::copy(&job, several).await?,
            }
            for channel in &some {
                if families.end(channel) {
                    family::check(&job, head_of(channel)).await?;
                }
            }
            Ok(())
        }));
    }
    while let Some(done) = walks.join_next().await {
        flat(done)?;
    }
    Ok(())
}

/// Each large one by itself, then the small ones by the group.
fn groups(large: Vec<ChannelRow>, small: Vec<ChannelRow>) -> impl Iterator<Item = Vec<ChannelRow>> {
    let mut small = small.into_iter();
    let small = std::iter::from_fn(move || {
        let some: Vec<_> = small.by_ref().take(small::AT_ONCE).collect();
        (!some.is_empty()).then_some(some)
    });
    large.into_iter().map(|one| vec![one]).chain(small)
}

fn flat(done: Result<Result<(), Stop>, tokio::task::JoinError>) -> Result<(), Stop> {
    match done {
        Ok(result) => result,
        Err(err) => Err(anyhow::Error::from(err).into()),
    }
}

/// Asks how large each channel is, for the order of the walk and the time left.
async fn sizes(job: &Arc<Job>) -> Result<(), Stop> {
    let mut asked = JoinSet::new();
    let all = job.state.store.discord_channels(job.guild_column()).await?;
    // Discord counts the threads with their channel.
    let mut in_threads: HashMap<Snowflake, i64> = HashMap::new();
    for thread in all.iter().filter(|c| c.is_thread()) {
        *in_threads.entry(head_of(thread)).or_default() += thread.expected;
    }
    for channel in all {
        let is_new = channel.state == ChannelState::Waiting && channel.expected == 0;
        if !is_new
            || channel.is_thread()
            || channel.is_forum()
            || channel.kind == 4
            || channel.top.is_none()
        {
            continue;
        }
        let job = job.clone();
        let elsewhere = in_threads.get(&channel.snowflake).copied().unwrap_or(0);
        asked.spawn(crate::blocking::boxed(async move {
            let id = channel.snowflake;
            match job.source.count(id.0, (None, None)).await {
                Ok(Some(count)) => Ok(job
                    .state
                    .store
                    .expect_in_discord_channel(id, (count as i64 - elsewhere).max(0))
                    .await?),
                Err(err @ (ReadError::Ended(_) | ReadError::Token)) => Err(Stop::from(err)),
                // Search may be off or still being built; the walk finds the size out itself.
                Ok(None) | Err(_) => Ok(()),
            }
        }));
    }
    while let Some(done) = asked.join_next().await {
        flat(done)?;
    }
    Ok(())
}

/// Everything about one channel but the check, which its whole family shares.
pub(super) async fn one(job: &Job, channel: &ChannelRow) -> Result<(), Stop> {
    let id = channel.snowflake;
    if channel.is_forum() {
        posts::of_forum(job, channel).await?;
        return Ok(was_read(job, id).await?);
    }
    let result = async {
        if channel.state != ChannelState::Checking {
            history(job, channel).await?;
        }
        pins(job, channel).await?;
        posts::of_loose_threads(job, channel).await
    }
    .await;
    settle(job, channel, result).await
}

/// Without one Discord leaves the time of the last pin out, which spares most threads a request.
async fn has_pins(job: &Job, id: Snowflake) -> anyhow::Result<bool> {
    let raw = job.state.store.discord_channel_raw(id).await?;
    Ok(raw.is_none_or(|raw| raw["last_pin_timestamp"].is_string()))
}

/// A channel that cannot be read is noted and left; anything else stops the copy.
pub(super) async fn settle(
    job: &Job,
    channel: &ChannelRow,
    result: Result<(), Trouble>,
) -> Result<(), Stop> {
    let state = match result {
        Ok(()) => return Ok(()),
        Err(Trouble::Read(ReadError::Forbidden)) => {
            job.note("no_access", &channel.name, MAY_NOT_READ).await?;
            ChannelState::NoAccess
        }
        // The report names it when the administrator is asked about it.
        Err(Trouble::Read(ReadError::NotFound)) => ChannelState::Gone,
        Err(trouble) => return Err(trouble.into()),
    };
    job.state
        .store
        .set_discord_channel_state(channel.snowflake, state)
        .await?;
    Ok(())
}

impl From<Trouble> for Stop {
    fn from(trouble: Trouble) -> Self {
        match trouble {
            Trouble::Read(err) => err.into(),
            Trouble::Here(err) => err.into(),
        }
    }
}

/// Keeps what Discord answered apart from what went wrong here.
#[derive(Debug)]
pub(super) enum Trouble {
    Read(ReadError),
    Here(anyhow::Error),
}

impl From<ReadError> for Trouble {
    fn from(err: ReadError) -> Self {
        Self::Read(err)
    }
}

impl From<anyhow::Error> for Trouble {
    fn from(err: anyhow::Error) -> Self {
        Self::Here(err)
    }
}

async fn history(job: &Job, channel: &ChannelRow) -> Result<(), Trouble> {
    let Some(channel_id) = channel.channel_id else {
        return Ok(was_read(job, channel.snowflake).await?);
    };
    let id = channel.snowflake;
    let start = match channel.before {
        Some(before) => before,
        None => Snowflake(newest_of(job, channel).await?.0 + 1),
    };
    let mut left = (channel.expected - channel.copied).max(0) as u64;
    let mut page = words::page(job, (id, Cursor::Before(start.0)), left).await?;
    let mut seen = channel.before;
    let reads = job.activity.reads(channel);
    seen.iter().for_each(|before| reads.reached(*before));
    loop {
        let Some(oldest) = page.iter().filter_map(|m| inbound::id(&m["id"])).min() else {
            match rights::end(job, channel, (seen, seen.unwrap_or(start))).await? {
                End::More(older) => page = older,
                End::Reached | End::Emptied => break,
            }
            continue;
        };
        seen = Some(oldest);
        left = left.saturating_sub(page.len() as u64);
        // A short page is the last one, unless Discord counted more; `End::More` lacks one message.
        let is_last = page.len() < PAGE - 1 && left == 0;
        let write = write(job, (id, channel_id), &page, (oldest, is_last));
        if is_last {
            return write.await;
        }
        let ask = words::page(job, (id, Cursor::Before(oldest.0)), left);
        let (written, next) = tokio::join!(write, ask);
        written?;
        reads.reached(oldest);
        page = next?;
    }
    Ok(was_read(job, id).await?)
}

/// Up to where a channel is history. What came later is appended, in the order it came among
/// what is said here: a channel that was empty when it was first seen has no newest message.
pub(super) async fn newest_of(job: &Job, channel: &ChannelRow) -> anyhow::Result<Snowflake> {
    if let Some(top) = channel.top {
        return Ok(top);
    }
    let store = &job.state.store;
    let seen = store.discord_channel_seen_at(channel.snowflake).await?;
    Ok(Snowflake(family::id_at(seen).saturating_sub(1)))
}

/// The check comes next; a last page says so itself.
async fn was_read(job: &Job, id: Snowflake) -> anyhow::Result<()> {
    let _turn = job.writing.lock().await;
    job.state
        .store
        .set_discord_channel_state(id, ChannelState::Checking)
        .await
}

/// A page in slim-m's terms: messages newest first, everybody new in it, and what to report.
pub(super) struct Read {
    pub messages: Vec<PlacedMessage>,
    pub people: Vec<PersonRow>,
    pub notes: Vec<Note>,
    /// Messages of the page that are not placed, and why.
    pub uneven: Vec<(Snowflake, Uneven)>,
}

pub(super) fn read(job: &Job, page: &[Value]) -> Read {
    let mut read = Read {
        messages: Vec::with_capacity(page.len()),
        people: Vec::new(),
        notes: Vec::new(),
        uneven: Vec::new(),
    };
    let book = job.book.read().expect("nothing panics under this lock");
    for value in page {
        let mut uneven = |why| {
            read.uneven
                .extend(inbound::id(&value["id"]).map(|id| (id, why)))
        };
        match map(value, &book) {
            Some(Mapped::Placed(message, person)) => {
                read.messages.push(*message);
                if let Some(person) = person
                    && !read
                        .people
                        .iter()
                        .any(|known| known.snowflake == person.snowflake)
                {
                    read.people.push(*person);
                }
            }
            Some(Mapped::Blocked) => {
                uneven(Uneven::LeftOut);
                read.notes.push(tally(
                    "left_out_on_request",
                    "messages",
                    "their author asked to be left out",
                ));
            }
            Some(Mapped::Pointer) => uneven(Uneven::Pointer),
            None => {
                uneven(Uneven::Unreadable);
                read.notes.push(tally(
                    "unreadable",
                    "messages",
                    "Discord sent something that is no message",
                ));
            }
        }
    }
    drop(book);
    // Discord sends newest first; the order of a page decides the order here.
    read.messages
        .arrange_by_key(|message| std::cmp::Reverse(message.snowflake));
    read
}

async fn write(
    job: &Job,
    (channel, channel_id): (Snowflake, ChannelId),
    page: &[Value],
    (oldest, is_last): (Snowflake, bool),
) -> Result<(), Trouble> {
    let read = read(job, page);
    let _turn = job.writing.lock().await;
    let accounts = accounts(job, &read.messages);
    let page = Page {
        import: job.id,
        key: &job.key,
        guild: job.guild,
        channel,
        channel_id,
        messages: &read.messages,
        people: &read.people,
        before: Some(oldest),
        is_last,
        notes: &read.notes,
        uneven: &read.uneven,
    };
    let written = job.state.store.write_discord_page(&page, &accounts).await?;
    remember(job, &read.people, &written.people);
    if read.messages.iter().any(|m| !m.files.is_empty()) {
        job.new_files.notify_waiters();
    }
    Ok(())
}

/// The accounts of a page's authors, as far as they are known.
pub(super) fn accounts(
    job: &Job,
    messages: &[PlacedMessage],
) -> std::collections::HashMap<Snowflake, crate::ids::UserId> {
    let book = job.book.read().expect("nothing panics under this lock");
    let authors = messages.iter().filter_map(|m| m.author);
    authors
        .filter_map(|id| Some((id, *book.accounts.get(&id)?)))
        .collect()
}

pub(super) fn remember(
    job: &Job,
    people: &[PersonRow],
    written: &[(Snowflake, crate::ids::UserId)],
) {
    if written.is_empty() {
        return;
    }
    let mut book = job.book.write().expect("nothing panics under this lock");
    // Somebody who asked to be left out meanwhile is not among the written ones.
    for (id, account) in written {
        book.accounts.insert(*id, *account);
        if let Some(row) = people.iter().find(|row| row.snowflake == id.0) {
            book.people
                .entry(*id)
                .or_insert_with(|| row.display_name.clone());
        }
    }
}

/// Pins with the time each was made; a pinned message that was not copied has none here.
pub(super) async fn pins(job: &Job, channel: &ChannelRow) -> Result<(), Trouble> {
    let Some(channel_id) = channel.channel_id else {
        return Ok(());
    };
    if !has_pins(job, channel.snowflake).await? {
        return Ok(());
    }
    let mut before: Option<String> = None;
    loop {
        let answer = job
            .patiently(|| job.source.pins(channel.snowflake.0, before.clone()))
            .await;
        let answer = match answer {
            Ok(answer) => answer,
            // Reading works without the right to see pins; the messages are here either way.
            Err(ReadError::Refused { .. } | ReadError::Forbidden) => {
                job.note("not_read", &channel.name, "pins").await?;
                return Ok(());
            }
            Err(err) => return Err(err.into()),
        };
        let items = inbound::list(&answer["items"]);
        let pins: Vec<_> = items
            .iter()
            .filter_map(|item| {
                let id = inbound::id(&item["message"]["id"])?;
                let at = item["pinned_at"]
                    .as_str()
                    .and_then(slimm_discord::time::parse)?;
                Some((
                    crate::ids::MessageId(id.imported_uuid(Kind::Message, &job.key)),
                    at,
                ))
            })
            .collect();
        if !pins.is_empty() {
            let _turn = job.writing.lock().await;
            job.state
                .store
                .pin_discord_messages(channel_id, &pins)
                .await?;
        }
        let last = items
            .last()
            .and_then(|item| inbound::text(&item["pinned_at"]));
        if answer["has_more"] != true || last.is_none() || last == before {
            return Ok(());
        }
        before = last;
    }
}
