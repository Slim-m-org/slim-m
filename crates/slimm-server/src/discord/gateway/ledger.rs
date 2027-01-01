// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the sessions of all bots hold in memory, and who gives way when it is too much.
//!
//! A bot has a share, and all bots together have a limit. Past either the frames kept for a
//! bot's return go first, the oldest of the bot that holds the most. A bot that holds no more
//! than an even part never loses anything to the others, and neither does a session that has
//! not yet shown its first frames to anybody.

use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError, Weak};

use crate::arrange::Arrange as _;
use crate::ids::UserId;

/// What all sessions together may hold.
pub(super) const HELD_IN_ALL: usize = 128 * 1024 * 1024;
/// What the sessions of one bot may hold.
pub(super) const HELD_BY_ONE: usize = HELD_IN_ALL / 4;

fn lock<T>(what: &Mutex<T>) -> MutexGuard<'_, T> {
    what.lock().unwrap_or_else(PoisonError::into_inner)
}

#[derive(Default)]
pub(crate) struct Ledger {
    in_all: AtomicUsize,
    bots: Mutex<HashMap<UserId, Weak<Share>>>,
}

/// What one bot's sessions hold.
pub(super) struct Share {
    ledger: Arc<Ledger>,
    bytes: AtomicUsize,
    sessions: Mutex<Vec<Weak<Kept>>>,
}

/// The frames one session keeps to send again.
#[derive(Default)]
pub(super) struct Kept {
    queue: Mutex<Queue>,
    pub(super) bytes: Arc<AtomicUsize>,
}

#[derive(Default)]
pub(super) struct Queue {
    pub(super) frames: VecDeque<(u64, Held)>,
    /// Until its first connection has them, a session's frames are its beginning, not a copy.
    pub(super) is_shown: bool,
}

/// A frame counted where it is held for as long as it is.
pub(super) struct Held {
    pub(super) text: Arc<str>,
    here: Arc<AtomicUsize>,
    share: Arc<Share>,
}

impl Held {
    pub(super) fn new(text: Arc<str>, here: &Arc<AtomicUsize>, share: &Arc<Share>) -> Self {
        here.fetch_add(text.len(), Ordering::Relaxed);
        share.bytes.fetch_add(text.len(), Ordering::Relaxed);
        let in_all = &share.ledger.in_all;
        in_all.fetch_add(text.len(), Ordering::Relaxed);
        Self {
            text,
            here: here.clone(),
            share: share.clone(),
        }
    }
}

impl Drop for Held {
    fn drop(&mut self) {
        let len = self.text.len();
        self.here.fetch_sub(len, Ordering::Relaxed);
        self.share.bytes.fetch_sub(len, Ordering::Relaxed);
        self.share.ledger.in_all.fetch_sub(len, Ordering::Relaxed);
    }
}

impl Kept {
    pub(super) fn queue(&self) -> MutexGuard<'_, Queue> {
        lock(&self.queue)
    }
}

impl Ledger {
    /// The share all sessions of `bot` count towards.
    pub(super) fn share_of(self: &Arc<Self>, bot: UserId) -> Arc<Share> {
        let mut bots = lock(&self.bots);
        if let Some(share) = bots.get(&bot).and_then(Weak::upgrade) {
            return share;
        }
        bots.retain(|_, share| share.strong_count() > 0);
        let share = Arc::new(Share {
            ledger: self.clone(),
            bytes: AtomicUsize::new(0),
            sessions: Mutex::default(),
        });
        bots.insert(bot, Arc::downgrade(&share));
        share
    }

    fn shares(&self) -> Vec<Arc<Share>> {
        lock(&self.bots)
            .values()
            .filter_map(Weak::upgrade)
            .collect()
    }

    fn is_over(&self, more: usize) -> bool {
        self.in_all.load(Ordering::Relaxed) + more > HELD_IN_ALL
    }

    #[cfg(test)]
    pub(super) fn held(&self) -> usize {
        self.in_all.load(Ordering::Relaxed)
    }
}

impl Share {
    /// A place for the frames of one more session.
    pub(super) fn keeper(&self) -> Arc<Kept> {
        let kept = Arc::<Kept>::default();
        let mut sessions = lock(&self.sessions);
        sessions.retain(|one| one.strong_count() > 0);
        sessions.push(Arc::downgrade(&kept));
        kept
    }

    fn held(&self) -> usize {
        self.bytes.load(Ordering::Relaxed)
    }

    /// Whether this bot may not hold `more`.
    pub(super) fn is_full(&self, more: usize) -> bool {
        let held = self.held() + more;
        held > HELD_BY_ONE
            || self.ledger.is_over(more) && held > HELD_IN_ALL / self.ledger.shares().len().max(1)
    }

    /// Makes room after something was added.
    pub(super) fn relieve(&self) {
        while self.held() > HELD_BY_ONE && self.give_up_one() {}
        while self.ledger.is_over(0) {
            let mut all = self.ledger.shares();
            let even = HELD_IN_ALL / all.len().max(1);
            all.retain(|share| share.held() > even);
            all.arrange_by_key(|share| std::cmp::Reverse(share.held()));
            if !all.iter().any(|share| share.give_up_one()) {
                return;
            }
        }
    }

    /// Drops the oldest frame of the session that keeps the most. False when none has any.
    fn give_up_one(&self) -> bool {
        let sessions: Vec<Arc<Kept>> = lock(&self.sessions)
            .iter()
            .filter_map(Weak::upgrade)
            .collect();
        let most = sessions
            .iter()
            .filter(|one| one.queue().is_shown)
            .max_by_key(|one| one.bytes.load(Ordering::Relaxed));
        most.is_some_and(|one| one.queue().frames.pop_front().is_some())
    }
}
