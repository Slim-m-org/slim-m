// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the bot may read. Without Read Message History Discord answers with an empty
//! list and no error, so an empty page is never taken for the end without asking here.

use std::collections::HashMap;
use std::time::{Duration, Instant};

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

/// After an empty page: whether it was the end. A message that was read there before has to be
/// readable still; without one the bot's rights decide.
pub(super) async fn is_end(
    job: &Job,
    channel: &ChannelRow,
    seen: Option<Snowflake>,
) -> Result<(), Trouble> {
    let answered = Instant::now();
    if seen.is_none() && channel.top.is_none() && channel.copied == 0 {
        // Nothing was ever said there, so an older answer will do: a server has many of these.
        let since = answered.checked_sub(FRESH).unwrap_or(answered);
        return Ok(must_read(job, channel, since).await?);
    }
    if let Some(seen) = seen {
        let up_to = Cursor::Before(seen.0 + 1);
        let page = job
            .patiently(|| job.source.page(channel.snowflake.0, up_to, 0))
            .await?;
        if !page.is_empty() {
            return Ok(());
        }
    }
    Ok(must_read(job, channel, answered).await?)
}
