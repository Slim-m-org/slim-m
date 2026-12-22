// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The sessions a bot can still come back to.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use tokio::sync::mpsc;

use super::session::Order;
use crate::ids::UserId;

/// Sessions one bot may hold at a time; past it the oldest ends.
const PER_BOT: usize = 16;

pub(super) struct Entry {
    pub(super) bot: UserId,
    /// Which part of the bot it is, for one that runs in several.
    pub(super) shard: [u32; 2],
    pub(super) orders: mpsc::Sender<Order>,
    /// Counts up, so the oldest is known.
    number: u64,
}

#[derive(Clone, Default)]
pub(crate) struct Sessions(Arc<Mutex<(u64, HashMap<String, Entry>)>>);

impl Sessions {
    fn all(&self) -> MutexGuard<'_, (u64, HashMap<String, Entry>)> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Adds a session and returns those it takes the place of: the same part of the bot
    /// left without a connection, and whatever is over the limit.
    pub(super) fn add(
        &self,
        id: String,
        (bot, shard): (UserId, [u32; 2]),
        orders: mpsc::Sender<Order>,
    ) -> Vec<mpsc::Sender<Order>> {
        let mut all = self.all();
        let (count, sessions) = &mut *all;
        *count += 1;
        let entry = Entry {
            bot,
            shard,
            orders,
            number: *count,
        };
        let mut theirs: Vec<_> = sessions.values().filter(|one| one.bot == bot).collect();
        theirs.sort_by_key(|one| std::cmp::Reverse(one.number));
        let over = theirs.iter().skip(PER_BOT - 1);
        let ended = over.map(|one| one.orders.clone()).collect();
        sessions.insert(id, entry);
        ended
    }

    /// The other sessions of the same part of the bot.
    pub(super) fn twins(&self, id: &str) -> Vec<mpsc::Sender<Order>> {
        let all = self.all();
        let Some(own) = all.1.get(id) else {
            return Vec::new();
        };
        let twins = all.1.iter().filter(|(other, one)| {
            other.as_str() != id && one.bot == own.bot && one.shard == own.shard
        });
        twins.map(|(_, one)| one.orders.clone()).collect()
    }

    pub(super) fn find(&self, id: &str, bot: UserId) -> Option<mpsc::Sender<Order>> {
        let all = self.all();
        let found = all.1.get(id).filter(|one| one.bot == bot)?;
        Some(found.orders.clone())
    }

    pub(super) fn remove(&self, id: &str) {
        self.all().1.remove(id);
    }
}
