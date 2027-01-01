// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! More messages from Discord than one channel takes at once. Here a bot may write so many and
//! no more, and Discord as a whole gets the same for each channel. What is above that is not
//! lost: from then on the channel is read from Discord at that speed, until nothing is left.

use std::collections::HashMap;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use slimm_discord::ids::Snowflake;
use slimm_discord::inbound;
use slimm_discord_reader::{Cursor, ReadError};

use super::catch_up::PAGE;
use super::job::Job;
use super::{Trouble, compare, inbound as events, rights};
use crate::arrange::Arrange as _;
use crate::ids::ChannelId;
use crate::ratelimit::Class;
use crate::store::discord_import::written_at;
use crate::store::discord_link::{LinkedChannel, Side};

const LOOK_EVERY: Duration = Duration::from_secs(1);

/// What is left for each channel, as for an account that writes here.
pub(super) struct Inflow {
    left: Mutex<HashMap<ChannelId, (f64, Instant)>>,
    budget: (f64, f64),
}

impl Inflow {
    pub fn new(budget: Option<(f64, f64)>) -> Self {
        Self {
            left: Mutex::default(),
            budget: budget.unwrap_or_else(|| Class::Write.budget()),
        }
    }

    /// Takes up to `wanted` messages, and says how many may come now.
    pub fn take(&self, channel: ChannelId, wanted: usize, now: Instant) -> usize {
        let (burst, refill) = self.budget;
        let left_of = |left: f64, at: Instant| {
            (left + now.duration_since(at).as_secs_f64() * refill).min(burst)
        };
        let mut all = self.left.lock().expect("nothing panics under this lock");
        let left = all
            .get(&channel)
            .map_or(burst, |(left, at)| left_of(*left, *at));
        let taken = (left.max(0.0) as usize).min(wanted);
        // A channel that rested long enough is like one that never had anything.
        all.retain(|_, (left, at)| left_of(*left, *at) < burst);
        all.insert(channel, (left - taken as f64, now));
        taken
    }
}

pub(super) async fn run(job: &Job) -> Result<(), Trouble> {
    loop {
        tokio::select! {
            () = job.fell_behind.notified() => {}
            () = tokio::time::sleep(LOOK_EVERY) => {}
        }
        job.until_live().await;
        if job.is_ending() {
            return Ok(());
        }
        let all = job.state.store.discord_link_channels().await?;
        for channel in all.iter().filter(|channel| channel.behind_to.is_some()) {
            match some(job, channel).await {
                Ok(()) => {}
                Err(Trouble::There(err @ (ReadError::Ended(_) | ReadError::Token))) => {
                    return Err(err.into());
                }
                Err(Trouble::There(err)) => {
                    tracing::warn!(error = %err, "what came from Discord at once waits");
                }
                Err(here) => return Err(here),
            }
        }
    }
}

/// As much of a channel as may come now.
async fn some(job: &Job, channel: &LinkedChannel) -> Result<(), Trouble> {
    let store = &job.state.store;
    let (Some(place), Some(to)) = (channel.snowflake, channel.behind_to) else {
        return Ok(());
    };
    // It was closed meanwhile, and what is closed starts at its newest message.
    if !rights::is_open_now(job, channel, Side::Discord).await? {
        store
            .withhold_discord_stretch(channel.id, (Snowflake(channel.read_to.0 + 1), to))
            .await?;
        store.caught_up_with_discord(channel.id, to).await?;
        return Ok(());
    }
    if channel.closed_in.is_some() {
        // Opened this moment, so it is read as it is next time.
        return Ok(());
    }
    let most = job.inflow.take(channel.id, PAGE, Instant::now());
    if most == 0 {
        return Ok(());
    }
    let asked = Instant::now();
    let after = Cursor::After(channel.read_to.0);
    let page = job.source.page(place.0, after, u64::MAX);
    let mut page = match page.await {
        Ok(page) => page,
        // Nobody may read it any more, or it is gone, and so is what waited.
        Err(ReadError::Forbidden | ReadError::NotFound) => {
            store.caught_up_with_discord(channel.id, to).await?;
            return Ok(());
        }
        Err(err) => return Err(err.into()),
    };
    let id = |value: &serde_json::Value| inbound::id(&value["id"]).unwrap_or_default();
    page.arrange_by_key(id);
    let is_rest = page.len() < PAGE;
    let is_all = page.len() <= most;
    page.truncate(most);
    // An event that comes meanwhile waits until this is written down.
    let applying = job.applying.lock().await;
    let is_new = |value: &&serde_json::Value| written_at(id(value)) >= channel.open_since;
    let new: Vec<_> = page.iter().filter(is_new).cloned().collect();
    events::create(job, channel, &new).await?;
    for value in &new {
        if applying.is_told_since(id(value), asked) {
            // It says something else by now, and that event found nothing here to change.
            store.note_from_discord(place, id(value), false).await?;
            job.noted.notify_one();
        } else if has_marks(value) {
            compare::marks(job, channel.id, (id(value), value)).await?;
        }
    }
    let read_to = page.last().map_or(channel.read_to, id);
    // Everything there is was read, also when the last ones were deleted again.
    let read_to = match is_rest && is_all {
        true => Snowflake(read_to.0.max(to.0)),
        false => read_to,
    };
    store.discord_link_read_to(channel.id, read_to).await?;
    store.caught_up_with_discord(channel.id, read_to).await?;
    drop(applying);
    Ok(())
}

fn has_marks(value: &serde_json::Value) -> bool {
    !inbound::list(&value["reactions"]).is_empty() || value["pinned"] == true
}

#[cfg(test)]
mod tests {
    use uuid::Uuid;

    use super::*;

    #[test]
    fn a_channel_takes_what_a_bot_may_write() {
        let (inflow, now) = (Inflow::new(None), Instant::now());
        let (one, other) = (ChannelId(Uuid::from_u128(1)), ChannelId(Uuid::from_u128(2)));
        let taken = (0..100).filter(|_| inflow.take(one, 1, now) == 1).count();
        let (burst, refill) = Class::Write.budget();
        assert_eq!(taken, burst as usize);
        assert_eq!(inflow.take(other, 100, now), burst as usize);
        let later = now + Duration::from_secs(2);
        assert_eq!(inflow.take(one, 100, later), (refill * 2.0) as usize);
    }
}
