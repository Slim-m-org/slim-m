// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the bot may read. Without Read Message History Discord answers with an empty
//! list and no error, so an empty page is never taken for the end without asking here.

use std::collections::HashMap;
use std::time::{Duration, Instant};

use serde_json::Value;
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound;
use slimm_discord::inbound_space::{Channel, Guild, Rule};
use slimm_discord::permissions::VIEW_CHANNEL;
use slimm_discord::reach::{READ_MESSAGE_HISTORY, Reach};
use slimm_discord_reader::{Cursor, ReadError};
use tokio::sync::Mutex;

use super::family::head_of;
use super::job::Job;
use super::walk::Trouble;
use super::words;
use crate::store::discord_import::ChannelRow;

/// How old the bot's rights may be for a channel that is empty anyway.
const FRESH: Duration = Duration::from_secs(10 * 60);

/// The bot's rights in every channel, asked for once by however many walks want to know.
#[derive(Default)]
pub(super) struct Rights(Mutex<Option<Known>>);

struct Known {
    asked_at: Instant,
    readable: HashMap<Snowflake, bool>,
}

async fn ask(job: &Job) -> Result<Known, ReadError> {
    let asked_at = Instant::now();
    let broken = || ReadError::Unavailable("Discord sent no server".to_owned());
    let guild = job.patiently(|| job.source.guild()).await?;
    let guild = Guild::read(&guild).ok_or_else(broken)?;
    let me = job.patiently(|| job.source.me()).await?;
    let id = inbound::id(&me["user"]["id"]);
    let roles = inbound::list(&me["roles"]);
    let roles: Vec<Snowflake> = roles.iter().filter_map(inbound::id).collect();
    let reach = Reach::of(&guild);
    let needed = VIEW_CHANNEL | READ_MESSAGE_HISTORY;
    let may_read = |rules: &[Rule]| reach.rights(id, &roles, rules) & needed == needed;
    let channels = job.patiently(|| job.source.channels()).await?;
    let readable = channels
        .iter()
        .filter_map(Channel::read)
        .map(|channel| (channel.id, may_read(&channel.rules)))
        .collect();
    Ok(Known { asked_at, readable })
}

/// Whether the bot may read what was said in a channel, as Discord says after `since`.
async fn may_read(job: &Job, channel: &ChannelRow, since: Instant) -> Result<bool, ReadError> {
    if !job.source.is_live() {
        return Ok(true);
    }
    let mut known = job.rights.0.lock().await;
    if known.as_ref().is_none_or(|known| known.asked_at < since) {
        *known = Some(ask(job).await?);
    }
    let readable = known.as_ref().map(|known| &known.readable);
    let head = head_of(channel);
    let may = readable.and_then(|readable| readable.get(&head)).copied();
    may.ok_or(ReadError::NotFound)
}

/// Refuses a channel that would only look empty.
async fn must_read(job: &Job, channel: &ChannelRow, since: Instant) -> Result<(), ReadError> {
    match may_read(job, channel, since).await? {
        true => Ok(()),
        false => Err(ReadError::Forbidden),
    }
}

/// After a page with nothing newer than `seen`: whether the bot still reads the channel. A message
/// that was read there before proves it; without one the bot's rights decide.
pub(super) async fn still_reads(
    job: &Job,
    channel: &ChannelRow,
    seen: Snowflake,
) -> Result<(), Trouble> {
    let answered = Instant::now();
    if !page(job, channel, Cursor::Before(seen.0 + 1))
        .await?
        .is_empty()
    {
        return Ok(());
    }
    Ok(must_read(job, channel, answered).await?)
}

/// What an empty page below some message means.
pub(super) enum End {
    /// Another answer shows that nothing older is there.
    Reached,
    /// Discord shows nothing in the whole channel, however often it is asked.
    Emptied,
    /// It was a mistake: these are older.
    More(Vec<Value>),
}

/// How long to wait before each time a channel is asked that lost everything it had.
const ASKED_AFTER: [Duration; 3] = [
    Duration::ZERO,
    Duration::from_secs(2),
    Duration::from_secs(5),
];

/// After an empty page below `below`: whether that was the end. What is missing here is deleted
/// for good, so one empty answer proves nothing: the oldest message has to show it.
pub(super) async fn end(
    job: &Job,
    channel: &ChannelRow,
    (seen, below): (Option<Snowflake>, Snowflake),
) -> Result<End, Trouble> {
    let has_none_here = seen.is_none() && channel.copied == 0;
    if has_none_here && channel.top.is_none() {
        // Nothing was ever said there, so an older answer will do: a server has many of these.
        let now = Instant::now();
        must_read(job, channel, now.checked_sub(FRESH).unwrap_or(now)).await?;
        return Ok(End::Reached);
    }
    let is_live = job.source.is_live();
    let times = if has_none_here || !is_live {
        1
    } else {
        ASKED_AFTER.len()
    };
    // With the last one that was read in it, a page is not empty at the end either.
    let from = seen.map_or(below.0, |seen| seen.0 + 1);
    let mut is_empty = true;
    for wait in &ASKED_AFTER[..times] {
        tokio::time::sleep(*wait).await;
        let answered = Instant::now();
        let mut found = page(job, channel, Cursor::Before(from)).await?;
        let shows_any = !found.is_empty();
        found.retain(|message| inbound::id(&message["id"]).is_some_and(|id| id < below));
        if !found.is_empty() {
            return Ok(End::More(found));
        }
        if shows_any {
            return Ok(End::Reached);
        }
        let oldest = page(job, channel, Cursor::After(0)).await?;
        let oldest = oldest.iter().filter_map(|m| inbound::id(&m["id"])).min();
        is_empty = oldest.is_none();
        match oldest {
            Some(oldest) if oldest >= below => return Ok(End::Reached),
            Some(_) => {}
            None => must_read(job, channel, answered).await?,
        }
    }
    match is_empty {
        true => Ok(End::Emptied),
        false => {
            Err(ReadError::Unavailable("it showed older messages and then none".to_owned()).into())
        }
    }
}

async fn page(job: &Job, channel: &ChannelRow, cursor: Cursor) -> Result<Vec<Value>, ReadError> {
    words::page(job, (channel.snowflake, cursor), 0).await
}
