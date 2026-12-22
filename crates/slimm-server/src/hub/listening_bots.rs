// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which bots have a Discord-shaped session that hears of a command, and in which places.
//!
//! Presence cannot say it: a bot's native socket has no frame for a command, and a session
//! whose connection just broke still keeps what happens for the bot that comes back to it.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use crate::ids::UserId;

/// How many sessions of one bot hear of the server, and how many of private messages.
type Ears = [usize; 2];

#[derive(Clone, Default)]
pub struct ListeningBots(Arc<Mutex<HashMap<UserId, Ears>>>);

/// One session that listens; dropping it takes the session off the list.
pub struct Listening {
    bots: ListeningBots,
    bot: UserId,
    ears: Ears,
}

impl ListeningBots {
    fn all(&self) -> MutexGuard<'_, HashMap<UserId, Ears>> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Counts a session of `bot` that hears of the server, of private messages, or of both.
    pub fn listen(&self, bot: UserId, to_server: bool, to_private: bool) -> Listening {
        let ears = [usize::from(to_server), usize::from(to_private)];
        let mut all = self.all();
        let known = all.entry(bot).or_default();
        for (known, more) in known.iter_mut().zip(ears) {
            *known += more;
        }
        drop(all);
        Listening {
            bots: self.clone(),
            bot,
            ears,
        }
    }

    /// Whether some session of `bot` hears of a command given in such a place.
    pub fn hears(&self, bot: UserId, is_private: bool) -> bool {
        let all = self.all();
        all.get(&bot)
            .is_some_and(|ears| ears[usize::from(is_private)] > 0)
    }
}

impl Drop for Listening {
    fn drop(&mut self) {
        let mut all = self.bots.all();
        let Some(known) = all.get_mut(&self.bot) else {
            return;
        };
        for (known, less) in known.iter_mut().zip(self.ears) {
            *known = known.saturating_sub(less);
        }
        if *known == [0, 0] {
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
        let both = bots.listen(bot, true, true);
        drop(server);
        assert_eq!(hears(), (true, true));
        drop(both);
        assert_eq!(hears(), (false, false));
        assert!(bots.all().is_empty());
    }
}
