// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The webhooks the link posts through: up to four in a channel, another only when the others
//! have no room left.

use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use slimm_discord::ids::Snowflake;
use slimm_discord_reader::{Config, ReadError, Webhook, Writer};
use uuid::Uuid;

use super::Trouble;
use super::job::Job;
use crate::admin_alerts::{AlertKind, Notifier};
use crate::store::Store;
use crate::store::discord_link::Hook;

const MOST: usize = 4;
/// One may post five times in two seconds. The fifth would empty it, and then all wait.
const ROOM: usize = 4;
const WINDOW: Duration = Duration::from_secs(2);

#[derive(Default)]
struct Known {
    of: HashMap<Snowflake, Vec<Webhook>>,
    /// Channels whose webhooks were read on Discord since the start.
    asked: HashSet<Snowflake>,
    /// Everyone that was ever ours, gone ones as well.
    ours: HashSet<Snowflake>,
    /// Channels in which Discord allows no more webhooks.
    full: HashSet<Snowflake>,
    /// When each one posted lately.
    used: HashMap<u64, VecDeque<Instant>>,
    /// Addresses that did not work, by their key. Discord can go on listing them.
    refused: HashSet<String>,
    /// Channels in which somebody changed webhooks.
    changed: HashSet<Snowflake>,
}

impl Known {
    fn has_room(&mut self, hook: u64, now: Instant) -> bool {
        let used = self.used.entry(hook).or_default();
        while used
            .front()
            .is_some_and(|at| now.duration_since(*at) >= WINDOW)
        {
            used.pop_front();
        }
        used.len() < ROOM
    }

    /// The first with room, so that what somebody says in a row comes from one webhook. When
    /// none has any, `or_any` takes the one that rested longest.
    fn take(&mut self, channel: Snowflake, or_any: bool) -> Option<Webhook> {
        let now = Instant::now();
        let of = self.of.get(&channel).cloned().unwrap_or_default();
        let free = of.iter().find(|hook| self.has_room(hook.id, now));
        let rested = || {
            of.iter()
                .min_by_key(|hook| self.used.get(&hook.id).and_then(|used| used.back()))
        };
        let hook = free.or_else(|| rested().filter(|_| or_any))?.clone();
        self.used.entry(hook.id).or_default().push_back(now);
        Some(hook)
    }
}

pub(super) struct Hooks {
    link: Uuid,
    name: String,
    known: Mutex<Known>,
    /// Two lines of one channel must not make a webhook each.
    making: tokio::sync::Mutex<()>,
    has_changed: tokio::sync::Notify,
}

fn reader_hook(hook: Hook, name: &str) -> Webhook {
    Webhook {
        id: hook.id.0,
        channel: hook.channel.0,
        name: name.to_owned(),
        token: hook.token,
    }
}

impl Hooks {
    pub async fn load(store: &Store, link: Uuid) -> anyhow::Result<Self> {
        // Its own number tells it from the webhooks of another Space with the same bot.
        let name = format!("slim-m link {}", &link.simple().to_string()[20..]);
        let mut known = Known::default();
        for (hook, _) in store.discord_webhooks().await? {
            let of = known.of.entry(hook.channel).or_default();
            of.push(reader_hook(hook, &name));
        }
        known.ours.extend(store.discord_webhook_ids().await?);
        Ok(Self {
            link,
            name,
            known: Mutex::new(known),
            making: tokio::sync::Mutex::default(),
            has_changed: tokio::sync::Notify::new(),
        })
    }

    fn known(&self) -> std::sync::MutexGuard<'_, Known> {
        self.known.lock().expect("nothing panics under this lock")
    }

    pub fn is_ours(&self, id: Snowflake) -> bool {
        self.known().ours.contains(&id)
    }

    pub fn find(&self, id: Snowflake) -> Option<Webhook> {
        let known = self.known();
        let mut all = known.of.values().flatten();
        all.find(|hook| hook.id == id.0).cloned()
    }

    /// The webhook the next message of a channel goes through.
    pub async fn next(
        &self,
        (store, writer): (&Store, &Writer),
        channel: Snowflake,
    ) -> Result<Webhook, Trouble> {
        if let Some(hook) = self.known().take(channel, false) {
            return Ok(hook);
        }
        let count = self.count(channel);
        if count < MOST && !self.known().full.contains(&channel) {
            self.make((store, writer), channel, count + 1).await?;
        }
        let hook = self.known().take(channel, true);
        hook.ok_or(Trouble::There(ReadError::NotFound))
    }

    fn count(&self, channel: Snowflake) -> usize {
        self.known().of.get(&channel).map_or(0, Vec::len)
    }

    async fn make(
        &self,
        (store, writer): (&Store, &Writer),
        channel: Snowflake,
        wanted: usize,
    ) -> Result<(), Trouble> {
        let _one = self.making.lock().await;
        if !self.known().asked.contains(&channel) {
            // One that was made just before a crash is there and not written down.
            let there = writer.webhooks(channel.0).await?;
            let is_good = |hook: &Webhook| {
                hook.name == self.name && !self.known().refused.contains(&hook.token)
            };
            let there: Vec<_> = there.into_iter().filter(is_good).collect();
            for hook in &there {
                self.keep(store, hook).await?;
            }
            let mut known = self.known();
            known.of.insert(channel, there);
            known.asked.insert(channel);
        }
        while self.count(channel) < wanted {
            let made = match writer.make_webhook(channel.0, &self.name).await {
                Ok(made) => made,
                // Discord allows fifteen in a channel, and one is enough to go on.
                Err(ReadError::Refused { .. }) if self.count(channel) > 0 => {
                    self.known().full.insert(channel);
                    return Ok(());
                }
                Err(err) => {
                    self.known().asked.remove(&channel);
                    return Err(err.into());
                }
            };
            self.keep(store, &made).await?;
            self.known().of.entry(channel).or_default().push(made);
        }
        Ok(())
    }

    async fn keep(&self, store: &Store, hook: &Webhook) -> anyhow::Result<()> {
        let id = Snowflake(hook.id);
        let kept = Hook {
            id,
            channel: Snowflake(hook.channel),
            token: hook.token.clone(),
        };
        store.keep_discord_webhook(self.link, &kept).await?;
        self.known().ours.insert(id);
        Ok(())
    }

    /// Discord says that webhooks changed in this channel, and not which.
    pub fn changed(&self, channel: Snowflake) {
        let mut known = self.known();
        if known.of.get(&channel).is_some_and(|of| !of.is_empty()) {
            known.changed.insert(channel);
            self.has_changed.notify_one();
        }
    }

    /// Ours in a channel that are not in it any more on Discord.
    async fn missing(&self, writer: &Writer, channel: Snowflake) -> Result<Vec<Webhook>, Trouble> {
        // One that is just being made is in no list yet.
        let _one = self.making.lock().await;
        let mut ours = self.known().of.get(&channel).cloned().unwrap_or_default();
        let there = writer.webhooks(channel.0).await?;
        ours.retain(|hook| there.iter().all(|one| one.id != hook.id));
        Ok(ours)
    }

    /// It does not work any more, or not where it should.
    pub async fn gone(&self, store: &Store, hook: &Webhook) -> anyhow::Result<()> {
        let channel = Snowflake(hook.channel);
        {
            let mut known = self.known();
            known.asked.remove(&channel);
            known.full.remove(&channel);
            known.used.remove(&hook.id);
            known.refused.insert(hook.token.clone());
            if let Some(of) = known.of.get_mut(&channel) {
                of.retain(|one| one.id != hook.id);
            }
        }
        store.drop_discord_webhook(Snowflake(hook.id)).await
    }
}

/// Whether one of ours writes into another channel than it was made for. Then nothing goes
/// through it any more, because those who read there may be others.
pub(super) async fn is_moved(job: &Job, hook: &Webhook) -> Result<bool, Trouble> {
    match job.writer.place_of(hook).await {
        Ok(place) if place == hook.channel => Ok(false),
        Ok(_) => {
            moved_away(job, hook).await?;
            Ok(true)
        }
        Err(ReadError::Webhook | ReadError::NotFound) => {
            job.hooks.gone(&job.state.store, hook).await?;
            Ok(true)
        }
        Err(err) => Err(err.into()),
    }
}

/// Somebody moved it, so it is taken away and whoever runs the Space hears of it.
pub(super) async fn moved_away(job: &Job, hook: &Webhook) -> Result<(), Trouble> {
    match job.writer.unmake_webhook(hook).await {
        Err(err @ (ReadError::Ended(_) | ReadError::Token)) => return Err(err.into()),
        Err(err) => tracing::warn!(error = %err, "a webhook that was moved is still there"),
        Ok(()) => {}
    }
    job.hooks.gone(&job.state.store, hook).await?;
    let detail = "A Discord sync webhook was moved to another channel on Discord. It is no longer used, and what it posted there is removed. Check who can manage webhooks there.";
    Notifier::from_state(&job.state)
        .raise(AlertKind::DiscordLink, "a moved webhook", detail)
        .await;
    Ok(())
}

/// Looks after webhooks that somebody else changed.
pub(super) async fn watch(job: &Job) -> Result<(), Trouble> {
    loop {
        job.hooks.has_changed.notified().await;
        let changed: Vec<_> = job.hooks.known().changed.drain().collect();
        for channel in changed {
            let looked = async {
                for hook in job.hooks.missing(&job.writer, channel).await? {
                    is_moved(job, &hook).await?;
                }
                Ok(())
            };
            match looked.await {
                Err(Trouble::There(err @ (ReadError::Ended(_) | ReadError::Token))) => {
                    return Err(err.into());
                }
                // Every message is compared with its channel anyway.
                Err(Trouble::There(err)) => {
                    tracing::debug!(error = %err, "webhooks could not be looked at");
                }
                Err(here) => return Err(here),
                Ok(()) => {}
            }
        }
    }
}

/// The key that goes with every request, where one does, and the address it is for.
pub(super) type Way = (Option<String>, Config);

/// Deletes every webhook of a link that is over, which works without the bot. What Discord
/// does not answer to now is tried again at the next start.
pub(super) async fn remove_all(
    store: &Store,
    (own, gate): (Way, Option<Way>),
) -> anyhow::Result<()> {
    for (hook, is_hosted) in store.discord_webhooks().await? {
        let id = hook.id;
        let way = match is_hosted {
            true => gate.as_ref(),
            false => Some(&own),
        };
        // Whoever hosted this Space deleted them with the sync.
        let Some((key, config)) = way else {
            store.drop_discord_webhook(id).await?;
            continue;
        };
        match reader_hook(hook, "").remove(config, key.as_deref()).await {
            Ok(()) | Err(ReadError::Token | ReadError::Forbidden | ReadError::Webhook) => {
                store.drop_discord_webhook(id).await?;
            }
            Err(err) => tracing::warn!(error = %err, "a webhook of an ended link is still there"),
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    const CHANNEL: Snowflake = Snowflake(7);

    fn known(hooks: &[u64]) -> Known {
        let hook = |id: &u64| Webhook {
            id: *id,
            channel: CHANNEL.0,
            name: String::new(),
            token: String::new(),
        };
        let mut known = Known::default();
        known.of.insert(CHANNEL, hooks.iter().map(hook).collect());
        known
    }

    #[test]
    fn one_stays_in_use_until_it_has_no_room() {
        let mut known = known(&[1, 2]);
        let mut take = |or_any| known.take(CHANNEL, or_any).map(|hook| hook.id);
        let taken: Vec<_> = (0..ROOM * 2).map(|_| take(false)).collect();
        let (first, second) = taken.split_at(ROOM);
        assert!(first.iter().all(|id| *id == Some(1)));
        assert!(second.iter().all(|id| *id == Some(2)));
        assert_eq!(take(false), None);
        assert_eq!(take(true), Some(1), "the one that rested longest");
        assert_eq!(take(true), Some(2));
    }

    #[test]
    fn one_that_rested_has_room_again() {
        let mut known = known(&[1]);
        let long_ago = Instant::now().checked_sub(WINDOW).unwrap();
        known.used.insert(1, vec![long_ago; ROOM].into());
        assert!(known.take(CHANNEL, false).is_some());
        assert_eq!(known.used[&1].len(), 1);
    }
}
