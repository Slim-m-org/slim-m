// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What every part of a running link shares.

use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex, RwLock};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord_reader::{Source, Writer};
use tokio::sync::{Notify, watch};
use uuid::Uuid;

use super::echoes::Echoes;
use super::flood::Inflow;
use super::hooks::Hooks;
use super::world::World;
use crate::discord::import::hand::Hand;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::state::AppState;
use crate::store::discord_link::{LinkedChannel, number_of};
use crate::store::now_ms;

/// What the owner of the Space chose; both are off at first.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Options {
    /// When a channel is deleted on one side, delete it on the other side too, with everything in it.
    pub follow_channel_deletes: bool,
    /// When somebody is banned on Discord, ban them here too if they linked their Discord account.
    pub follow_bans: bool,
}

pub(super) struct Job {
    pub state: AppState,
    pub id: Uuid,
    pub bot: Snowflake,
    /// Where people outside reach this server, when whoever runs it has said so.
    pub address: Option<String>,
    pub cdn: String,
    /// The bot is the one of whoever hosts this Space.
    pub is_hosted: bool,
    /// Whether that bot may write there at all.
    pub may_write: std::sync::atomic::AtomicBool,
    /// Channels, names and everything that is said go from here to Discord too. Only in tests.
    pub carries_all: bool,
    /// False only where nobody may be woken, as in a test on a real server.
    pub may_ping: bool,
    pub options: RwLock<Options>,
    pub writer: Writer,
    pub source: Arc<dyn Source>,
    pub hand: Hand,
    pub world: RwLock<World>,
    pub pace: super::pace::Pace,
    pub hooks: Hooks,
    pub echoes: Echoes,
    pub inflow: Inflow,
    /// More came for some channel than it takes at once.
    pub fell_behind: Notify,
    /// Discord tells of every change to a member by itself.
    pub hears_members: bool,
    /// Held while what is known about somebody there changes.
    pub knowing: tokio::sync::Mutex<()>,
    /// Held while a channel is made on Discord and until its number is written down, or its own
    /// event would look like the news of another channel. What applies events never waits for it.
    pub making: tokio::sync::Mutex<()>,
    /// What the link heard here of channels since it listens.
    pub news_of_channels: Mutex<Heard>,
    /// Only deletes that were held back still cross, and then the link ends.
    pub is_ending: watch::Sender<bool>,
    /// Room for files that are in memory on their way to Discord, in KiB.
    pub room: tokio::sync::Semaphore,
    /// Something here changed that may have to go there.
    pub news_here: Notify,
    /// A message of Discord was noted to be looked at once more.
    pub noted: Notify,
    /// Where Discord does not let the bot write, whatever its rules say.
    pub refused: super::rights::Refused,
    /// Rights or channels moved on either side.
    pub rights_moved: Notify,
    /// The same, for the watch over names, new channels and deleted ones.
    pub channels_moved: Notify,
    /// The server there has emoji this Space may not have.
    pub new_emoji: Notify,
    /// Channels whose new name is on its way to Discord.
    pub renaming: Mutex<HashSet<Snowflake>>,
    /// When the owner there agreed: channels made here before that stay here.
    pub since: i64,
    /// False while what was missed is read: nothing goes out by rights that may be old.
    pub live: watch::Sender<bool>,
    /// When the last session began.
    pub fresh_at: Mutex<Instant>,
    /// Something of Discord is being applied or not yet written down as heard.
    pub is_hearing: std::sync::atomic::AtomicBool,
    /// When the sync first ran; what was said before is history.
    pub began: i64,
    /// Channels and threads in which something may have been missed that is not read yet.
    pub to_read: std::sync::atomic::AtomicUsize,
    /// Events of Discord that wait to be applied.
    pub waiting: std::sync::atomic::AtomicUsize,
    /// The largest file Discord took so far when it refused one that its rules allow.
    pub file_most: std::sync::atomic::AtomicU64,
    /// One thread is opened at a time, so that both sides never open two for one.
    pub opening: tokio::sync::Mutex<()>,
    /// Channels with threads that hang off nothing yet.
    pub loose: Mutex<HashSet<Snowflake>>,
    /// Held while something of Discord is applied.
    pub applying: tokio::sync::Mutex<Told>,
    /// When reactions were last counted by asking, so that an event does not count them twice.
    /// Kept until an event comes that is younger, however long that waited.
    pub counted: Mutex<HashMap<Snowflake, Instant>>,
}

/// News of a channel can be behind what is already stored of it, so whoever decides by the news
/// has to know whether they are here yet.
pub(super) struct Heard {
    /// News of everything made after this either came or is still to come.
    since: i64,
    /// Whether everybody could read the channel all the time since it was heard of.
    open: HashMap<ChannelId, bool>,
}

impl Default for Heard {
    fn default() -> Self {
        Self {
            since: i64::MAX,
            open: HashMap::new(),
        }
    }
}

impl Heard {
    pub fn of(&mut self, channel: ChannelId, is_open: bool) {
        // News can pass each other, and one that was closed once stays doubtful.
        let known = self.open.entry(channel).or_insert(is_open);
        *known &= is_open;
    }

    pub fn forget(&mut self, channel: ChannelId) {
        self.open.remove(&channel);
    }

    /// Rules moved that can have closed any channel.
    pub fn doubt_all(&mut self) {
        self.open.values_mut().for_each(|is_open| *is_open = false);
    }

    /// The ear opened or lost something: what was made before now is not told any more.
    pub fn start_over(&mut self) {
        self.since = now_ms();
        self.open.clear();
    }

    pub fn is_to_come(&self, channel: ChannelId, made_at: i64) -> bool {
        let is_late = now_ms().saturating_sub(made_at) > NEWS_MOST_MS;
        made_at > self.since && !is_late && !self.open.contains_key(&channel)
    }

    pub fn was_always_open(&self, channel: ChannelId) -> bool {
        self.open.get(&channel).copied().unwrap_or(false)
    }
}

/// News that takes longer than this is lost, and then the channel begins at its newest message.
const NEWS_MOST_MS: i64 = 30_000;

/// All channels together hold this much of files in memory.
pub(super) const ROOM_KIB: usize = 64 * 1024;

impl Job {
    pub fn is_ending(&self) -> bool {
        *self.is_ending.borrow()
    }

    pub fn heard(&self) -> std::sync::MutexGuard<'_, Heard> {
        let news = self.news_of_channels.lock();
        news.expect("nothing panics under this lock")
    }

    pub fn guild(&self) -> Snowflake {
        self.hand.guild()
    }

    /// A channel with a thread that does not hang off a message yet.
    pub fn leave_loose(&self, head: Snowflake) {
        let mut loose = self.loose.lock().expect("nothing panics under this lock");
        loose.insert(head);
    }

    /// The owner of the Space, in whose name goes what somebody on Discord may do here.
    pub async fn owner(&self) -> anyhow::Result<Option<UserId>> {
        crate::http::space_owner::settled_owner(&self.state).await
    }

    pub fn options(&self) -> Options {
        let options = self.options.read().expect("nothing panics under this lock");
        options.clone()
    }

    pub fn set_options(&self, options: Options) {
        *self
            .options
            .write()
            .expect("nothing panics under this lock") = options;
    }

    pub fn world<T>(&self, ask: impl FnOnce(&World) -> T) -> T {
        ask(&self.world.read().expect("nothing panics under this lock"))
    }

    /// The Discord number a message here was copied from.
    pub fn number_of(&self, message: MessageId) -> Option<Snowflake> {
        number_of(message.0, Kind::Message, self.hand.key())
    }

    /// Whether this server made a line up for a thread or a forum post.
    pub fn is_made_up(&self, message: MessageId) -> bool {
        let mut key = *self.hand.key();
        key[0] ^= 0xff;
        number_of(message.0, Kind::Message, &key).is_some()
    }

    /// The linked channel or thread with this number there.
    pub async fn channel(&self, there: Snowflake) -> anyhow::Result<Option<LinkedChannel>> {
        self.state.store.discord_link_channel_at(there).await
    }

    /// The channel there whose rules and webhooks a channel or thread uses.
    pub async fn head_of(&self, channel: &LinkedChannel) -> anyhow::Result<Option<Snowflake>> {
        let Some(parent) = channel.parent else {
            return Ok(channel.snowflake);
        };
        let head = self.state.store.discord_link_channel(parent).await?;
        Ok(head.and_then(|head| head.snowflake))
    }

    pub async fn until_live(&self) {
        let mut live = self.live.subscribe();
        // The sender is this job's own, so it is never gone.
        let _ = live.wait_for(|is_live| *is_live).await;
    }

    /// Channels, their rules or roles changed on either side.
    pub fn moved(&self) {
        self.rights_moved.notify_one();
        self.channels_moved.notify_one();
    }

    /// Whether a copy of the same server is running.
    pub async fn is_copying(&self) -> anyhow::Result<bool> {
        let import = self.state.store.latest_discord_import().await?;
        Ok(match import {
            Some(import) => self.state.discord_imports.is_working(import.id).await,
            None => false,
        })
    }

    /// Whether something of Discord waits, so that slow work should not go first.
    pub fn is_busy(&self) -> bool {
        self.waiting.load(std::sync::atomic::Ordering::Relaxed) > 0
    }

    /// Whether a reaction whose event came at `came` may be in a count already. For what Discord
    /// sends again after a cut nobody knows, and this process may not even have counted itself.
    pub fn may_be_counted(&self, message: Snowflake, came: Option<Instant>) -> bool {
        let Some(came) = came else { return true };
        let mut counted = self.counted.lock().expect("nothing panics under this lock");
        // Events are applied as they came, so what is old for this one is old for the next.
        counted.retain(|_, at| came < *at + COUNTED_LATELY);
        counted.contains_key(&message)
    }

    pub fn has_counted(&self, message: Snowflake) {
        let mut counted = self.counted.lock().expect("nothing panics under this lock");
        counted.insert(message, Instant::now());
    }
}

/// When Discord last told of a message, or of all: an answer asked for before that is old.
#[derive(Default)]
pub(super) struct Told {
    of: HashMap<Snowflake, Instant>,
    of_all: Option<Instant>,
}

/// No answer takes longer.
const TOLD_LATELY: Duration = Duration::from_secs(10 * 60);

impl Told {
    pub fn tell(&mut self, message: Snowflake) {
        self.of.retain(|_, at| at.elapsed() < TOLD_LATELY);
        self.of.insert(message, Instant::now());
    }

    pub fn tell_all(&mut self) {
        self.of_all = Some(Instant::now());
    }

    pub fn is_told_since(&self, message: Snowflake, asked: Instant) -> bool {
        let last = self.of.get(&message).max(self.of_all.as_ref());
        last.is_some_and(|at| *at >= asked)
    }
}

/// Events run a little behind the answers Discord gives when it is asked.
const COUNTED_LATELY: Duration = Duration::from_secs(3);

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_channel_whose_news_never_comes_is_not_waited_for_for_ever() {
        let channel = ChannelId::generate();
        let heard = Heard {
            since: now_ms() - 10 * NEWS_MOST_MS,
            ..Heard::default()
        };
        assert!(heard.is_to_come(channel, now_ms()));
        assert!(!heard.is_to_come(channel, now_ms() - 2 * NEWS_MOST_MS));
        assert!(!heard.was_always_open(channel));
    }

    #[test]
    fn late_news_of_an_open_channel_does_not_undo_that_it_was_closed() {
        let channel = ChannelId::generate();
        let mut heard = Heard::default();
        heard.of(channel, false);
        heard.of(channel, true);
        assert!(!heard.was_always_open(channel));
    }
}
