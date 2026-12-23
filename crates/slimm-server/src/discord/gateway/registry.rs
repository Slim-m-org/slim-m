// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The sessions a bot can still come back to, and how often it may start one.

use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use tokio::sync::mpsc;

use super::session::Order;
use crate::ids::UserId;

/// Sessions one bot may hold at a time; past it the oldest ends. That is sixteen parts, and
/// again as many for a new copy that starts before the old one stops.
const PER_BOT: usize = 2 * 16;
/// And all bots together, as many as there are connections.
const IN_ALL: usize = crate::hub::MAX_CONNECTIONS;
/// How often a bot may identify a day, as on Discord.
pub(crate) const STARTS_A_DAY: u32 = 1000;
const DAY: Duration = Duration::from_secs(24 * 60 * 60);
/// How many parts of a bot may start at once, as it is told.
pub(crate) const STARTS_AT_ONCE: usize = 8;
/// A library lets five seconds pass between the starts it sends. One that was slow on its way
/// and one that was quick arrive closer together than that.
const AT_ONCE: Duration = Duration::from_secs(4);
/// Discord lists all members to one bot this often.
const LIST_EVERY: Duration = Duration::from_secs(30);

/// How long one session may take to pass on that the bot left.
const GOODBYE: Duration = Duration::from_secs(1);

pub(super) struct Entry {
    pub(super) bot: UserId,
    /// Which part of the bot it is, for one that runs in several.
    pub(super) shard: [u32; 2],
    pub(super) orders: mpsc::Sender<Order>,
    /// Counts up, so the oldest is known.
    number: u64,
}

/// What one bot did lately. Only bots that signed in have one.
struct Habits {
    day: Instant,
    started: u32,
    lately: VecDeque<Instant>,
    listed: Option<Instant>,
}

/// Why a bot may not start a session now.
#[derive(Debug, PartialEq, Eq)]
pub(super) enum NotNow {
    /// Too many at once: it may try again on the same connection.
    Soon,
    /// It has used up its day.
    Spent,
}

#[derive(Default)]
struct All {
    count: u64,
    sessions: HashMap<String, Entry>,
    habits: HashMap<UserId, Habits>,
}

#[derive(Clone, Default)]
pub(crate) struct Sessions {
    all: Arc<Mutex<All>>,
    /// What the sessions hold in memory.
    pub(super) held: Arc<super::ledger::Ledger>,
    pub(super) shared: Arc<super::shared::Shared>,
    pub(super) leftovers: Arc<super::leftovers::Leftovers>,
    pub(super) audit: super::audit_feed::AuditFeed,
}

impl All {
    fn habits(&mut self, bot: UserId, now: Instant) -> &mut Habits {
        let habits = self.habits.entry(bot).or_insert(Habits {
            day: now,
            started: 0,
            lately: VecDeque::new(),
            listed: None,
        });
        if now.duration_since(habits.day) >= DAY {
            (habits.day, habits.started) = (now, 0);
        }
        habits
    }
}

impl Sessions {
    fn all(&self) -> MutexGuard<'_, All> {
        self.all.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Counts one identify of `bot`.
    pub(super) fn start(&self, bot: UserId, now: Instant) -> Result<(), NotNow> {
        let mut all = self.all();
        let habits = all.habits(bot, now);
        if habits.started >= STARTS_A_DAY {
            return Err(NotNow::Spent);
        }
        habits.lately.retain(|at| now.duration_since(*at) < AT_ONCE);
        if habits.lately.len() >= STARTS_AT_ONCE {
            return Err(NotNow::Soon);
        }
        habits.lately.push_back(now);
        habits.started += 1;
        Ok(())
    }

    /// A start that this server makes necessary does not count towards the day.
    pub(super) fn give_back_start(&self, bot: UserId) {
        let mut all = self.all();
        if let Some(habits) = all.habits.get_mut(&bot) {
            habits.started = habits.started.saturating_sub(1);
        }
    }

    /// How often `bot` may still identify, and how long until it has its whole day again.
    pub(crate) fn starts_left(&self, bot: UserId, now: Instant) -> (u32, Duration) {
        let mut all = self.all();
        let habits = all.habits(bot, now);
        let over = DAY.saturating_sub(now.duration_since(habits.day));
        (STARTS_A_DAY - habits.started, over)
    }

    /// Counts one request for every member; how long to wait when it is too soon for another.
    pub(super) fn list_members(&self, bot: UserId, now: Instant) -> Result<(), Duration> {
        let mut all = self.all();
        let habits = all.habits(bot, now);
        let since = habits.listed.map(|at| now.duration_since(at));
        if let Some(since) = since.filter(|since| *since < LIST_EVERY) {
            return Err(LIST_EVERY - since);
        }
        habits.listed = Some(now);
        Ok(())
    }

    /// Adds a session and returns those over the bot's limit, which are to end. `None` when
    /// all bots together have as many as there may be.
    pub(super) fn add(
        &self,
        id: String,
        (bot, shard): (UserId, [u32; 2]),
        orders: mpsc::Sender<Order>,
    ) -> Option<Vec<mpsc::Sender<Order>>> {
        let mut all = self.all();
        if all.sessions.len() >= IN_ALL {
            return None;
        }
        all.count += 1;
        let entry = Entry {
            bot,
            shard,
            orders,
            number: all.count,
        };
        let mut theirs: Vec<_> = all.sessions.values().filter(|one| one.bot == bot).collect();
        theirs.sort_by_key(|one| std::cmp::Reverse(one.number));
        let over = theirs.iter().skip(PER_BOT - 1);
        let ended = over.map(|one| one.orders.clone()).collect();
        all.sessions.insert(id, entry);
        Some(ended)
    }

    /// The other sessions of the bot, whichever part of it they are.
    pub(super) fn others(&self, id: &str, bot: UserId) -> Vec<mpsc::Sender<Order>> {
        let all = self.all();
        let others = all.sessions.iter();
        let others = others.filter(|(other, one)| other.as_str() != id && one.bot == bot);
        others.map(|(_, one)| one.orders.clone()).collect()
    }

    /// Tells every session of the bot that it left, and waits until they passed it on.
    pub(crate) async fn say_goodbye(&self, bot: UserId) {
        for session in self.others("", bot) {
            let (told, heard) = tokio::sync::oneshot::channel();
            if session.try_send(Order::Leave(told)).is_ok() {
                let _ = tokio::time::timeout(GOODBYE, heard).await;
            }
        }
    }

    /// Whether the same part of the bot has started another session since.
    pub(super) fn is_replaced(&self, id: &str) -> bool {
        let all = self.all();
        let Some(own) = all.sessions.get(id) else {
            return false;
        };
        let mut all = all.sessions.values();
        all.any(|one| one.bot == own.bot && one.shard == own.shard && one.number > own.number)
    }

    /// The other sessions of the same part of the bot.
    pub(super) fn twins(&self, id: &str) -> Vec<mpsc::Sender<Order>> {
        let all = self.all();
        let Some(own) = all.sessions.get(id) else {
            return Vec::new();
        };
        let twins = all.sessions.iter().filter(|(other, one)| {
            other.as_str() != id && one.bot == own.bot && one.shard == own.shard
        });
        twins.map(|(_, one)| one.orders.clone()).collect()
    }

    /// The sessions of a bot that the server's own events go to.
    fn of(&self, bot: UserId) -> Vec<mpsc::Sender<Order>> {
        let all = self.all();
        let theirs = all.sessions.values().filter(|one| one.bot == bot);
        theirs.map(|one| one.orders.clone()).collect()
    }

    pub(crate) fn any_of(&self, bot: UserId) -> bool {
        self.all().sessions.values().any(|one| one.bot == bot)
    }

    /// Tells a bot that it is in no call any more.
    pub(crate) async fn call_ended(&self, bot: UserId) {
        for session in self.of(bot) {
            let _ = session.send(Order::CallEnded).await;
        }
    }

    /// Tells a bot to open the voice connection of its call again.
    pub(crate) async fn call_restarted(&self, bot: UserId, token: &str) {
        for session in self.of(bot) {
            let _ = session.send(Order::CallRestarted(token.to_owned())).await;
        }
    }

    pub(super) fn find(&self, id: &str, bot: UserId) -> Option<mpsc::Sender<Order>> {
        let all = self.all();
        let found = all.sessions.get(id).filter(|one| one.bot == bot)?;
        Some(found.orders.clone())
    }

    pub(super) fn remove(&self, id: &str) {
        self.all().sessions.remove(id);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use uuid::Uuid;

    fn bot(number: u128) -> UserId {
        UserId(Uuid::from_u128(number))
    }

    fn orders() -> (mpsc::Sender<Order>, mpsc::Receiver<Order>) {
        mpsc::channel(1)
    }

    #[test]
    fn a_bots_oldest_session_ends_past_its_limit() {
        let sessions = Sessions::default();
        let inboxes: Vec<_> = (0..=PER_BOT).map(|_| orders()).collect();
        for (at, (sender, _)) in inboxes.iter().enumerate() {
            let shard = [u32::try_from(at).unwrap(), 99];
            let ended = sessions.add(format!("{at}"), (bot(1), shard), sender.clone());
            let ended = ended.unwrap();
            assert_eq!(ended.len(), usize::from(at == PER_BOT));
            assert!(ended.iter().all(|one| one.same_channel(&inboxes[0].0)));
        }
        let other = sessions.add("other".into(), (bot(2), [0, 1]), orders().0);
        assert!(other.unwrap().is_empty(), "another bot's are its own");
    }

    #[test]
    fn all_bots_together_have_a_limit() {
        let sessions = Sessions::default();
        let add = |at: usize| sessions.add(format!("{at}"), (bot(at as u128), [0, 1]), orders().0);
        assert!((0..IN_ALL).all(|at| add(at).is_some()));
        assert!(add(IN_ALL).is_none());
        sessions.remove("0");
        assert!(add(IN_ALL).is_some());
    }

    #[test]
    fn starts_are_counted_at_once_and_by_the_day() {
        let sessions = Sessions::default();
        let begin = Instant::now();
        for _ in 0..STARTS_AT_ONCE {
            assert_eq!(sessions.start(bot(1), begin), Ok(()));
        }
        assert_eq!(sessions.start(bot(1), begin), Err(NotNow::Soon));
        assert_eq!(sessions.start(bot(2), begin), Ok(()));
        let mut now = begin;
        let mut left = STARTS_A_DAY - STARTS_AT_ONCE as u32;
        while left > 0 {
            assert_eq!(sessions.starts_left(bot(1), now).0, left);
            now += AT_ONCE;
            assert_eq!(sessions.start(bot(1), now), Ok(()));
            left -= 1;
        }
        now += AT_ONCE;
        assert_eq!(sessions.start(bot(1), now), Err(NotNow::Spent));
        let (left, over) = sessions.starts_left(bot(1), now);
        assert_eq!((left, over), (0, DAY - now.duration_since(begin)));
        assert_eq!(sessions.start(bot(1), begin + DAY), Ok(()));
    }

    /// As discord.js does it: as many as it may at once, the next ones five seconds later.
    #[test]
    fn a_large_bot_starts_next_to_its_old_copy() {
        let sessions = Sessions::default();
        let begin = Instant::now();
        for copy in 0..2 {
            for part in 0..16_usize {
                let round = Duration::from_millis(5000 * (part / STARTS_AT_ONCE) as u64);
                // The earlier ones took longer to arrive.
                let late = Duration::from_millis(500 - 30 * part as u64);
                let now = begin + Duration::from_secs(60 * copy) + round + late;
                assert_eq!(sessions.start(bot(1), now), Ok(()), "{copy} {part}");
                let shard = [part as u32, 16];
                let ended = sessions.add(format!("{copy} {part}"), (bot(1), shard), orders().0);
                assert!(ended.unwrap().is_empty(), "the old copy goes on");
            }
        }
    }

    #[test]
    fn everybody_is_listed_twice_a_minute() {
        let sessions = Sessions::default();
        let begin = Instant::now();
        assert_eq!(sessions.list_members(bot(1), begin), Ok(()));
        let soon = begin + Duration::from_secs(10);
        let wait = Duration::from_secs(20);
        assert_eq!(sessions.list_members(bot(1), soon), Err(wait));
        assert_eq!(sessions.list_members(bot(2), soon), Ok(()));
        assert_eq!(sessions.list_members(bot(1), begin + LIST_EVERY), Ok(()));
    }
}
