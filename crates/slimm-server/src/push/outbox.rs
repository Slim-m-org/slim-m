// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Pushes that outlive the process: every message to push has a row from its own transaction on,
//! gone once the relay has answered. What a killed server leaves, or an unreachable relay, is
//! sent later under all the rules of that later moment.

use std::collections::HashSet;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use rand_core::{OsRng, RngCore};
use tokio::sync::Notify;

use super::{PushSender, SentMessage, deliver};
use crate::ids::{DeviceId, MessageId};
use crate::state::AppState;
use crate::store::{Store, WaitingPush, now_ms};

/// Apps that were connected come back first, so nobody is woken for what they are looking at.
const FIRST_LOOK_AFTER: Duration = Duration::from_secs(5);
/// A row whose sender ended without a word is found this late at most.
const LOOK_EVERY: Duration = Duration::from_secs(60);
/// A row that is due while its first try still runs must not turn the wait into a spin.
const LOOK_NO_SOONER: Duration = Duration::from_secs(1);
/// Answered pushes are taken out together, so a busy server writes once for all of them.
const SETTLE_TOGETHER: Duration = Duration::from_millis(100);
/// How much later than planned a new try may start, so servers do not all come back at once.
const LATE_PERCENT: u32 = 25;

/// How one try to push a message ended.
#[derive(Debug, PartialEq, Eq)]
pub(super) enum Outcome {
    /// Everybody it is for was woken or needs no wake.
    Settled,
    /// To be tried again, for these devices or for everybody.
    Unsent(Option<Vec<DeviceId>>),
}

#[derive(Default)]
pub(super) struct Outbox {
    /// Being pushed by this process, or answered and not yet taken out.
    in_flight: Mutex<HashSet<MessageId>>,
    settled: Mutex<Vec<MessageId>>,
    has_postponed: Notify,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

impl Outbox {
    /// False when this process is pushing `id` already.
    pub(super) fn begin(&self, id: MessageId) -> bool {
        lock(&self.in_flight).insert(id)
    }

    fn end(&self, id: MessageId) {
        lock(&self.in_flight).remove(&id);
    }

    pub(super) async fn finish(self: Arc<Self>, store: Store, id: MessageId, outcome: Outcome) {
        match outcome {
            Outcome::Settled => self.settle(store, id).await,
            Outcome::Unsent(waiting) => {
                let late = i64::from(OsRng.next_u32() % (LATE_PERCENT + 1));
                match store.postpone_push(id, waiting.as_deref(), late).await {
                    Ok(()) => self.has_postponed.notify_one(),
                    Err(err) => tracing::warn!(error = %err, "push: could not plan another try"),
                }
                self.end(id);
            }
        }
    }

    /// Whoever comes first waits and takes out what the others leave in the meantime.
    async fn settle(&self, store: Store, id: MessageId) {
        let is_first = {
            let mut settled = lock(&self.settled);
            settled.push(id);
            settled.len() == 1
        };
        if !is_first {
            return;
        }
        tokio::time::sleep(SETTLE_TOGETHER).await;
        let ids = std::mem::take(&mut *lock(&self.settled));
        match store.forget_pushes(ids.clone()).await {
            Ok(()) => ids.into_iter().for_each(|id| self.end(id)),
            // They stay in flight, or this process would send them a second time.
            Err(err) => tracing::warn!(error = %err, "push: could not take answered pushes out"),
        }
    }
}

/// Sends what an earlier process left and what the relay did not take, for the server's life.
pub fn spawn(state: AppState) {
    if !state.push.is_enabled() {
        return;
    }
    let started_at = now_ms();
    tokio::spawn(async move {
        tokio::time::sleep(FIRST_LOOK_AFTER).await;
        loop {
            if let Err(err) = pass(&state, started_at).await {
                tracing::warn!(error = %err, "push: could not look for waiting pushes");
            }
            let wait = until_next(&state.store).await;
            tokio::select! {
                () = tokio::time::sleep(wait) => {}
                () = state.push.outbox.has_postponed.notified() => {}
            }
        }
    });
}

async fn until_next(store: &Store) -> Duration {
    let next = store.next_push_try().await.ok().flatten();
    let wait = next.map_or(LOOK_EVERY, |at| {
        Duration::from_millis(u64::try_from(at - now_ms()).unwrap_or(0))
    });
    wait.clamp(LOOK_NO_SOONER, LOOK_EVERY)
}

/// Sends what is due now, and what a server from before `started_at` left. Newest first and one
/// after the other, so the older ones of a burst collapse into the newest.
pub async fn pass(state: &AppState, started_at: i64) -> anyhow::Result<()> {
    for id in state.store.due_pushes(now_ms(), started_at).await? {
        // Claimed before it is read: one that was answered a moment ago has no row any more.
        if !state.push.outbox.begin(id) {
            continue;
        }
        let outcome = match again(state, id).await {
            Ok(outcome) => outcome,
            Err(err) => {
                tracing::warn!(error = %err, "push: could not read a waiting push");
                Outcome::Unsent(None)
            }
        };
        let outbox = state.push.outbox.clone();
        tokio::spawn(outbox.finish(state.store.clone(), id, outcome));
    }
    Ok(())
}

async fn again(state: &AppState, id: MessageId) -> anyhow::Result<Outcome> {
    let (Some(enabled), Some(waiting)) = (
        state.push.inner.clone(),
        state.store.waiting_push(id).await?,
    ) else {
        return Ok(Outcome::Settled);
    };
    let WaitingPush {
        message,
        author_id,
        wake,
        only,
    } = waiting;
    let answered = message.reply_to_id.filter(|_| wake.mention_reply);
    let reply_ping = match answered {
        Some(parent) => {
            crate::http::reply_ping_target(state, message.channel_id, author_id, parent).await?
        }
        None => None,
    };
    let sent = SentMessage {
        channel_id: message.channel_id,
        author_id,
        message_id: message.id,
        seq: message.seq,
        content: message.content,
        presence: state.hub.presence(),
        reply_ping,
        mass_authority: wake.mass_authority,
        mention_only: wake.mention_only,
    };
    let PushSender {
        debounce,
        read_clear,
        ..
    } = state.push.clone();
    let gates = (debounce, read_clear);
    Ok(deliver::deliver(enabled, gates, state.store.clone(), sent, only).await)
}
