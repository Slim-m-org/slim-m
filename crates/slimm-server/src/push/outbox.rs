// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Pushes that outlive the process: every message to push has a row from its own transaction on,
//! gone once the relay has answered. What a killed server leaves, or an unreachable relay, is
//! sent later under all the rules of that later moment.

use std::collections::HashSet;
use std::future::Future;
use std::hash::{BuildHasher, RandomState};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use tokio::sync::{Notify, watch};

use super::new_contacts::Telling;
use super::{PushSender, SentMessage, deliver};
use crate::http::panic_guard;
use crate::ids::{ChannelId, DeviceId, MessageId};
use crate::sleep::work;
use crate::state::AppState;
use crate::store::{Resumed, Store, WaitingPush, now_ms};

/// Apps that were connected come back first, so nobody is woken for what they are looking at.
const FIRST_LOOK_AFTER: Duration = Duration::from_secs(5);
/// A row whose sender ended without a word is found this late at most.
const LOOK_EVERY: Duration = Duration::from_secs(60);
/// Rows that are due while their first try still runs, or a storm of failed ones, must not turn
/// the wait into a spin.
const LOOK_NO_SOONER: Duration = Duration::from_secs(1);
/// The next look after a try the relay did not answer.
const LET_THE_RELAY_BE: Duration = Duration::from_secs(30);
/// Answered pushes are taken out together, so a busy server writes once for all of them.
const SETTLE_TOGETHER: Duration = Duration::from_millis(100);
/// The wait before a removal that failed is tried again; it doubles up to [`LOOK_EVERY`].
const REMOVE_AGAIN: Duration = Duration::from_secs(1);
/// How long a stop waits for the relay once every request and write has ended: enough for one that
/// answers, and what it cuts off has its row.
const STOP_WAITS: Duration = Duration::from_secs(1);
/// How much of that a request under way gets, so there is time left to write down who is still open.
const STOP_ASKS: Duration = Duration::from_millis(700);
/// How much later than planned a new try may start, so servers do not all come back at once.
const LATE_PERCENT: u64 = 25;

/// How one try to push a message ended.
#[derive(Debug)]
pub(super) enum Outcome {
    /// Everybody it is for was woken or needs no wake.
    Settled,
    /// To be tried again.
    Unsent {
        /// For these devices, or for the same as in this try.
        waiting: Option<Vec<DeviceId>>,
        /// Whether the relay answered, so that others need not wait.
        was_answered: bool,
    },
    /// Some devices hear of it in a summary that is not out yet; the others are as in `rest`.
    Held {
        tellings: Vec<Telling>,
        rest: Box<Outcome>,
    },
}

impl Outcome {
    /// Something here failed before the relay was asked.
    pub(super) const NOT_TRIED: Self = Self::Unsent {
        waiting: None,
        was_answered: false,
    };

    pub(super) fn of(waiting: Vec<DeviceId>, was_answered: bool) -> Self {
        if waiting.is_empty() {
            return Self::Settled;
        }
        Self::Unsent {
            waiting: Some(waiting),
            was_answered,
        }
    }

    pub(super) fn held_until(self, tellings: Vec<Telling>) -> Self {
        if tellings.is_empty() {
            return self;
        }
        Self::Held {
            tellings,
            rest: Box::new(self),
        }
    }

    /// Whether the relay did not answer, so that others would only wait for it too.
    fn is_relay_silent(&self) -> bool {
        match self {
            Self::Settled => false,
            Self::Unsent { was_answered, .. } => !was_answered,
            Self::Held { rest, .. } => rest.is_relay_silent(),
        }
    }

    /// Waits for the summaries, and answers the devices still to be woken.
    async fn left(self) -> Left {
        let (tellings, rest) = match self {
            Self::Held { tellings, rest } => (tellings, *rest),
            rest => (Vec::new(), rest),
        };
        let mut untold = Vec::new();
        for telling in tellings {
            let device_id = telling.device_id;
            if !telling.was_told().await {
                untold.push(device_id);
            }
        }
        match rest {
            Self::Unsent { waiting: None, .. } => Left::SameAgain,
            Self::Unsent {
                waiting: Some(waiting),
                ..
            } => {
                untold.extend(waiting);
                Left::Devices(untold)
            }
            _ => Left::Devices(untold),
        }
    }
}

/// Whom a try leaves to be woken.
enum Left {
    /// Whoever the try was for.
    SameAgain,
    Devices(Vec<DeviceId>),
}

/// One try in a task of its own: a panic outside a request would end the whole server, and the
/// row would bring the same message back after its next start.
pub(super) async fn contained(delivery: impl Future<Output = Outcome> + Send + 'static) -> Outcome {
    let done = panic_guard::spawn_request(delivery).await;
    done.unwrap_or_else(|_| {
        tracing::error!("push: a delivery panicked");
        Outcome::Unsent {
            waiting: None,
            was_answered: true,
        }
    })
}

#[derive(Default)]
pub(super) struct Outbox {
    /// Being pushed by this process, or answered and not yet taken out.
    in_flight: Mutex<HashSet<MessageId>>,
    settled: Mutex<Vec<MessageId>>,
    has_postponed: Notify,
    has_ended_all: Notify,
    is_stopping: watch::Sender<bool>,
    /// One delay for all of a channel, so what waited together is one burst again.
    spread: RandomState,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

impl Outbox {
    /// False when this process is pushing `id` already.
    pub(super) fn begin(&self, id: MessageId) -> bool {
        lock(&self.in_flight).insert(id)
    }

    /// How much of its wait a try in `channel` comes later, so servers do not ask in step.
    fn late_percent(&self, channel: ChannelId) -> i64 {
        (self.spread.hash_one(channel) % (LATE_PERCENT + 1)) as i64
    }

    fn end(&self, id: MessageId) {
        let mut in_flight = lock(&self.in_flight);
        in_flight.remove(&id);
        if in_flight.is_empty() {
            self.has_ended_all.notify_waiters();
        }
    }

    /// For a stop: nothing that waits is begun any more, and this ends with the last push under
    /// way or after [`STOP_WAITS`]. One that is cut off keeps its row for the next start.
    pub(super) async fn finish_up(&self) {
        self.is_stopping.send_replace(true);
        let ended = tokio::time::timeout(STOP_WAITS, self.all_ended()).await;
        if ended.is_err() {
            let left = lock(&self.in_flight).len();
            tracing::info!(
                left,
                "push: the next start sends what the relay did not take"
            );
        }
    }

    /// Ends once the server is stopping; pending for ever while it is not.
    pub(super) async fn stopping(&self) {
        // The sender lives in `self`, so the wait cannot fail.
        let _ = self.is_stopping.subscribe().wait_for(|is| *is).await;
    }

    /// Ends when a request to the relay has to be given up because the server is stopping.
    pub(super) async fn stopping_and_out_of_time(&self) {
        self.stopping().await;
        tokio::time::sleep(STOP_ASKS).await;
    }

    async fn all_ended(&self) {
        loop {
            let has_ended_all = self.has_ended_all.notified();
            tokio::pin!(has_ended_all);
            // Before the look, so that an end in between is not missed.
            has_ended_all.as_mut().enable();
            if lock(&self.in_flight).is_empty() {
                return;
            }
            has_ended_all.await;
        }
    }

    pub(super) async fn finish(self: Arc<Self>, store: Store, id: MessageId, outcome: Outcome) {
        let waiting = match outcome.left().await {
            Left::Devices(devices) if devices.is_empty() => return self.settle(store, id).await,
            Left::Devices(devices) => Some(devices),
            Left::SameAgain => None,
        };
        let late = |channel| self.late_percent(channel);
        match store.postpone_push(id, waiting.as_deref(), &late).await {
            Ok(true) => self.has_postponed.notify_one(),
            Ok(false) => log_given_up(1),
            Err(err) => tracing::warn!(error = %err, "push: could not plan another try"),
        }
        self.end(id);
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
        let mut wait = SETTLE_TOGETHER;
        let mut again = REMOVE_AGAIN;
        loop {
            tokio::time::sleep(wait).await;
            let ids = std::mem::take(&mut *lock(&self.settled));
            let Err(err) = store.forget_pushes(&ids).await else {
                ids.into_iter().for_each(|id| self.end(id));
                return;
            };
            // They stay in flight meanwhile, or this process would send them a second time.
            tracing::warn!(error = %err, "push: could not take answered pushes out");
            lock(&self.settled).extend(ids);
            wait = again;
            again = (again * 2).min(LOOK_EVERY);
        }
    }
}

fn log_given_up(count: u64) {
    if count > 0 {
        tracing::warn!(
            count,
            "push: gave up on messages the relay did not take in time"
        );
    }
}

/// Sends what an earlier process left and what the relay did not take, for the server's life.
pub fn spawn_waiting_pushes(state: AppState) {
    let started_at = now_ms();
    crate::blocking::detached(async move {
        let Some(enabled) = state.push.inner.clone() else {
            if let Err(err) = state.store.drop_all_pushes().await {
                tracing::warn!(error = %err, "push: could not drop what waited for it");
            }
            return;
        };
        enabled.key.is_here().await;
        tokio::time::sleep(FIRST_LOOK_AFTER).await;
        loop {
            let working = work::pass().await;
            let looked = pass(&state, started_at).await;
            drop(working);
            match looked {
                Ok(true) => {}
                Ok(false) => {
                    tokio::time::sleep(LET_THE_RELAY_BE).await;
                    continue;
                }
                Err(err) => {
                    tracing::warn!(error = %err, "push: could not look for waiting pushes");
                }
            }
            tokio::time::sleep(LOOK_NO_SOONER).await;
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
    wait.min(LOOK_EVERY)
}

/// Sends what is due now, and what a server from before `started_at` left. Newest first and one
/// after the other, so the older ones of a burst collapse into the newest. False when it ended
/// early because the relay does not answer; the others would only wait for it in turn.
pub async fn pass(state: &AppState, started_at: i64) -> anyhow::Result<bool> {
    match state.store.drop_stale_pushes(now_ms()).await {
        Ok(count) => log_given_up(count),
        Err(err) => tracing::warn!(error = %err, "push: could not drop what is too old"),
    }
    let outbox = &state.push.outbox;
    for id in state.store.due_pushes(now_ms(), started_at).await? {
        if *outbox.is_stopping.borrow() {
            break;
        }
        // Claimed before it is read: one that was answered a moment ago has no row any more.
        if !outbox.begin(id) {
            continue;
        }
        let outcome = match again(state, id).await {
            Ok(outcome) => outcome,
            Err(err) => {
                tracing::warn!(error = %err, "push: could not read a waiting push");
                Outcome::NOT_TRIED
            }
        };
        let may_go_on = !outcome.is_relay_silent();
        work::spawn(
            "pushes",
            outbox.clone().finish(state.store.clone(), id, outcome),
        );
        if !may_go_on {
            return Ok(false);
        }
    }
    Ok(true)
}

async fn again(state: &AppState, id: MessageId) -> anyhow::Result<Outcome> {
    let Some(enabled) = state.push.ready() else {
        return Ok(Outcome::Settled);
    };
    let late = |channel| state.push.outbox.late_percent(channel);
    let waiting = match state.store.resume_push(id, &late).await? {
        Resumed::Try(waiting) => *waiting,
        Resumed::Nothing => return Ok(Outcome::Settled),
        Resumed::GivenUp => {
            log_given_up(1);
            return Ok(Outcome::Settled);
        }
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
        outbox,
        new_contacts,
        ..
    } = state.push.clone();
    let gates = (debounce, read_clear, outbox, new_contacts);
    let again = deliver::Again {
        only: only.map(|devices| devices.into_iter().zip(0..).collect()),
        here: Some(wake.here.unwrap_or_default().into_iter().collect()),
    };
    let delivery = deliver::deliver(enabled, gates, state.store.clone(), sent, again);
    Ok(contained(delivery).await)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn a_panic_is_one_more_way_to_fail() {
        let outcome = contained(async { panic!("on purpose") }).await;
        let may_go_on = matches!(
            outcome,
            Outcome::Unsent {
                waiting: None,
                was_answered: true
            }
        );
        assert!(may_go_on, "{outcome:?}");
    }
}
