// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Telling everybody that a poll is over. An app closes a poll by its own clock, but bots and
//! modules only know what they are told, so the server also tells of a poll that ran out.

use std::time::Duration;

use super::{Ticks, due_at, spawn_when_due};
use crate::hub::{Event, Hub, MessageEvent};
use crate::store::{EndedPoll, Store, now_ms};

const POLL_END_SWEEP_INTERVAL: Duration = Duration::from_secs(5);
/// Bots come back within this after a restart, and an end is told only once.
const FIRST_PASS_AFTER: Duration = Duration::from_secs(60);
/// A poll that ran out longer ago, with the server off, is not told any more.
const TOLD_FOR_MS: i64 = 24 * 60 * 60 * 1000;

pub(crate) fn spawn_poll_end_sweep(store: Store, hub: Hub) {
    // Not zero: the look at what is due would come after that tick, and wait for the next.
    let first = crate::sleep::unless_woken(FIRST_PASS_AFTER).max(Duration::from_millis(100));
    let ticks = Ticks::after(first, POLL_END_SWEEP_INTERVAL);
    let alarm = store.alarms.poll_end.clone();
    let looking = store.clone();
    let due = move || {
        let store = looking.clone();
        async move { due_at(store.next_poll_end_at().await) }
    };
    spawn_when_due(ticks, alarm, due, move || {
        let (store, hub) = (store.clone(), hub.clone());
        async move { run_poll_end_sweep_pass(&store, &hub).await }
    });
}

/// One pass: every poll that ran out since the last one is told as over, once.
pub async fn run_poll_end_sweep_pass(store: &Store, hub: &Hub) {
    match store.take_ended_polls(now_ms() - TOLD_FOR_MS).await {
        Ok(ended) => ended.into_iter().for_each(|poll| tell_poll_end(hub, poll)),
        Err(err) => tracing::warn!(?err, "could not tell of polls that ran out"),
    }
}

/// The one way a poll's end is told, whoever or whatever ended it.
pub(crate) fn tell_poll_end(hub: &Hub, poll: EndedPoll) {
    hub.publish(Event::Message(MessageEvent::PollVoted {
        channel_id: poll.channel_id,
        message_id: poll.message_id,
        options: poll.outcome.tally,
        runoff: poll.outcome.runoff,
        version: poll.outcome.version,
        cast: None,
        ended_at: Some(poll.at),
    }));
}
