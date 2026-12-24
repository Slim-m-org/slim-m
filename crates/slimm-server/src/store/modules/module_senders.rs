// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whose actions a module has been failing on, in its fail-open hooks, rooms and event runs, so
//! that one member alone cannot turn a module off for everybody. Kept in memory: a restart forgets it, which only delays a trip.
//!
//! It lives beside the stored failure count, so that whatever ends or clears that count does the
//! same here.

use std::collections::HashMap;
use std::sync::{Mutex, PoisonError};
use std::time::{Duration, Instant};

use uuid::Uuid;

use super::super::Store;
use crate::http::FAILURE_LIMIT;
use crate::ids::UserId;

/// Failures one sender may add to a module's streak, which keeps [`FAILURE_LIMIT`] out of their reach.
const SHARE: u32 = 2;
/// Senders a streak needs before it turns a module off.
const SENDERS_NEEDED: usize = 3;
/// How long a sender's run of failures is remembered after its latest one.
const RUN_LIFETIME: Duration = Duration::from_secs(24 * 60 * 60);

/// The kind of run a member's action caused; a success ends only its own kind's run of failures.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum RunSource {
    Hook,
    Event,
    Room,
}

const SOURCES: usize = 3;

struct Sender {
    /// What they added to the module's current streak; any success ends it.
    in_streak: u32,
    /// Their own failures since a success of their own, by [`RunSource`].
    in_a_row: [u32; SOURCES],
    last_failed: Instant,
}

pub(crate) struct Failed {
    /// Whether this failure still adds to the module's streak.
    pub(crate) counts: bool,
    /// Whether it is time to tell an admin about this sender's run of failures.
    pub(crate) alert: bool,
}

type Modules = HashMap<String, HashMap<UserId, Sender>>;

#[derive(Default)]
pub(crate) struct ModuleSenders(Mutex<Modules>);

impl ModuleSenders {
    fn lock(&self) -> std::sync::MutexGuard<'_, Modules> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Forgets the runs that are too old to say anything.
    pub(crate) fn expire(&self) {
        prune(&mut self.lock(), Instant::now());
    }

    /// Whether anything is remembered about `module_id`.
    pub(crate) fn tracks(&self, module_id: &str) -> bool {
        self.lock().contains_key(module_id)
    }

    pub(crate) fn succeeded(&self, module_id: &str, sender: UserId, source: RunSource) {
        let mut all = self.lock();
        restart(&mut all, module_id);
        let Some(senders) = all.get_mut(module_id) else {
            return;
        };
        if let Some(one) = senders.get_mut(&sender) {
            one.in_a_row[source as usize] = 0;
            if one.in_a_row == [0; SOURCES] {
                senders.remove(&sender);
            }
        }
    }

    pub(crate) fn failed(&self, module_id: &str, sender: UserId, source: RunSource) -> Failed {
        self.failed_at(module_id, (sender, source), Instant::now())
    }

    fn failed_at(
        &self,
        module_id: &str,
        (sender, source): (UserId, RunSource),
        now: Instant,
    ) -> Failed {
        let mut all = self.lock();
        prune(&mut all, now);
        let senders = all.entry(module_id.to_owned()).or_default();
        let one = senders.entry(sender).or_insert(Sender {
            in_streak: 0,
            in_a_row: [0; SOURCES],
            last_failed: now,
        });
        one.last_failed = now;
        let in_a_row = &mut one.in_a_row[source as usize];
        *in_a_row = in_a_row.saturating_add(1);
        let in_a_row = *in_a_row;
        let counts = one.in_streak < SHARE;
        one.in_streak += u32::from(counts);
        Failed {
            counts,
            alert: i64::from(in_a_row) % FAILURE_LIMIT == 0,
        }
    }

    /// Gives back the part of a share used by a failure that was not stored after all.
    pub(crate) fn not_counted(&self, module_id: &str, sender: UserId) {
        let mut all = self.lock();
        if let Some(one) = all.get_mut(module_id).and_then(|s| s.get_mut(&sender)) {
            one.in_streak = one.in_streak.saturating_sub(1);
        }
    }

    /// Whether the current streak comes from enough senders to be the module's own fault.
    pub(crate) fn several(&self, module_id: &str) -> bool {
        self.lock().get(module_id).is_some_and(|senders| {
            senders.values().filter(|one| one.in_streak > 0).count() >= SENDERS_NEEDED
        })
    }

    /// Whether one sender's run of failures is long enough to be worth an admin's look.
    pub(crate) fn keeps_failing(&self, module_id: &str) -> bool {
        self.lock().get(module_id).is_some_and(|senders| {
            senders
                .values()
                .flat_map(|one| one.in_a_row)
                .any(|in_a_row| i64::from(in_a_row) >= FAILURE_LIMIT)
        })
    }

    /// Who has a remembered run on `module_id`.
    pub(crate) fn of(&self, module_id: &str) -> Vec<UserId> {
        let all = self.lock();
        all.get(module_id)
            .map_or_else(Vec::new, |senders| senders.keys().copied().collect())
    }

    pub(crate) fn drop_sender(&self, module_id: &str, sender: UserId) {
        if let Some(senders) = self.lock().get_mut(module_id) {
            senders.remove(&sender);
        }
    }

    /// The stored count was cleared, so every sender's share is free again.
    pub(super) fn restart_streak(&self, module_id: &str) {
        restart(&mut self.lock(), module_id);
    }

    /// The module was turned off or on, replaced or removed: it starts from nothing.
    pub(super) fn forget(&self, module_id: &str) {
        self.lock().remove(module_id);
    }
}

fn prune(all: &mut Modules, now: Instant) {
    all.retain(|_, senders| {
        senders.retain(|_, one| now.duration_since(one.last_failed) < RUN_LIFETIME);
        !senders.is_empty()
    });
}

fn restart(all: &mut Modules, module_id: &str) {
    for one in all
        .get_mut(module_id)
        .into_iter()
        .flat_map(|s| s.values_mut())
    {
        one.in_streak = 0;
    }
}

impl Store {
    pub(crate) fn module_senders(&self) -> &ModuleSenders {
        &self.module_senders
    }

    /// Who a failure on `user`'s action counts as. A webhook counts as whoever holds its
    /// secret, so that one person's webhooks are not several senders; those nobody holds are one.
    pub(crate) async fn module_sender_for(&self, user: UserId) -> anyhow::Result<UserId> {
        let holder = sqlx::query_scalar!(
            r#"SELECT COALESCE(token_issued_by, created_by) AS "holder: UserId"
               FROM webhooks WHERE user_id = ?"#,
            user
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(holder.map_or(user, |holder| holder.unwrap_or(UserId(Uuid::nil()))))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_run_nothing_was_added_to_for_a_day_is_forgotten() {
        let senders = ModuleSenders::default();
        let (old, new) = (UserId(Uuid::now_v7()), UserId(Uuid::now_v7()));
        let now = Instant::now();
        for _ in 0..FAILURE_LIMIT {
            senders.failed_at("filter", (old, RunSource::Hook), now);
        }
        assert!(senders.lock()["filter"].contains_key(&old));
        senders.failed_at("filter", (new, RunSource::Hook), now + RUN_LIFETIME);
        let left = senders.lock();
        assert_eq!(left["filter"].keys().collect::<Vec<_>>(), [&new]);
    }
}
