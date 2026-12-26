// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which bots have a Discord-shaped session that hears of a command, and in which places.
//!
//! Presence cannot say it: a bot's native socket has no frame for a command, and a session
//! whose connection just broke still keeps what happens for the bot that comes back to it.
//! The same list carries the wish that a bot be told of the server once more.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use tokio::sync::watch;

use crate::ids::UserId;

/// How long the server is gone for a bot told of it anew, as after a real new invite. Some delete
/// what they keep about it and make it again in two tasks side by side, and with too little time
/// between, the deletion may end last.
pub(crate) const AWAY: Duration = Duration::from_secs(2);

/// How many sessions of one bot hear of the server, and how many of private messages.
type Ears = [usize; 2];

#[derive(Default)]
struct Heard {
    ears: Ears,
    /// Rises when the bot is to be told of the server once more.
    announced: watch::Sender<u64>,
    /// When it last rose.
    at: Option<Instant>,
}

impl Heard {
    fn is_away(&self) -> bool {
        self.at.is_some_and(|at| at.elapsed() < AWAY)
    }
}

#[derive(Clone, Default)]
pub struct ListeningBots {
    known: Arc<Mutex<HashMap<UserId, Heard>>>,
    is_closed: Arc<AtomicBool>,
}

/// One session that listens; dropping it takes the session off the list.
pub struct Listening {
    bots: ListeningBots,
    bot: UserId,
    ears: Ears,
    announced: watch::Receiver<u64>,
}

impl Listening {
    /// Returns when the bot is to be told of the server once more.
    pub async fn announced(&mut self) {
        if self.announced.changed().await.is_err() {
            std::future::pending().await
        }
    }
}

impl ListeningBots {
    fn all(&self) -> MutexGuard<'_, HashMap<UserId, Heard>> {
        self.known.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Bots written for Discord cannot connect to this server, because its operator said so.
    /// To be called before the router is built.
    pub fn close(&self) {
        self.is_closed.store(true, Ordering::Relaxed);
    }

    pub fn is_closed(&self) -> bool {
        self.is_closed.load(Ordering::Relaxed)
    }

    /// Counts a session of `bot` that hears of the server, of private messages, or of both.
    pub fn listen(&self, bot: UserId, to_server: bool, to_private: bool) -> Listening {
        let ears = [usize::from(to_server), usize::from(to_private)];
        let mut all = self.all();
        let known = all.entry(bot).or_default();
        for (known, more) in known.ears.iter_mut().zip(ears) {
            *known += more;
        }
        let announced = known.announced.subscribe();
        drop(all);
        Listening {
            bots: self.clone(),
            bot,
            ears,
            announced,
        }
    }

    /// Whether `bot` is between being told that it left and that it is back.
    pub fn is_announcing(&self, bot: UserId) -> bool {
        self.all().get(&bot).is_some_and(Heard::is_away)
    }

    /// Has the sessions of `bot` that hear of the server tell it of the server once more. `false`
    /// when there is none, or one telling is still under way.
    pub fn announce(&self, bot: UserId) -> bool {
        let mut all = self.all();
        let heard = all.get_mut(&bot);
        let heard = heard.filter(|heard| heard.ears[0] > 0 && !heard.is_away());
        heard.is_some_and(|heard| {
            heard.at = Some(Instant::now());
            heard.announced.send_modify(|times| *times += 1);
            true
        })
    }

    /// Whether some session of `bot` hears of a command given in such a place.
    pub fn hears(&self, bot: UserId, is_private: bool) -> bool {
        let all = self.all();
        all.get(&bot)
            .is_some_and(|heard| heard.ears[usize::from(is_private)] > 0)
    }
}

impl Drop for Listening {
    fn drop(&mut self) {
        let mut all = self.bots.all();
        let Some(known) = all.get_mut(&self.bot) else {
            return;
        };
        for (known, less) in known.ears.iter_mut().zip(self.ears) {
            *known = known.saturating_sub(less);
        }
        if known.ears == [0, 0] {
            all.remove(&self.bot);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use uuid::Uuid;

    #[test]
    fn a_bot_listens_as_long_as_one_of_its_sessions_does() {
        let bots = ListeningBots::default();
        let bot = UserId(Uuid::from_u128(1));
        let hears = || (bots.hears(bot, false), bots.hears(bot, true));
        assert_eq!(hears(), (false, false));
        let server = bots.listen(bot, true, false);
        assert_eq!(hears(), (true, false));
        assert!(bots.announce(bot));
        let both = bots.listen(bot, true, true);
        drop(server);
        assert_eq!(hears(), (true, true));
        drop(both);
        assert_eq!(hears(), (false, false));
        assert!(!bots.announce(bot));
        assert!(bots.all().is_empty());
    }
}
