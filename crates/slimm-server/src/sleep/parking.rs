// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! App sockets whose other end the front door keeps while no server runs: the order to leave them
//! to it, who they belong to, and which server may take them up again.

use std::sync::{Mutex, OnceLock, PoisonError};
use std::time::Duration;

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::work;
use crate::hub::Hub;
use crate::ids::{DeviceId, UserId};

/// How long the sockets may take to leave, and how long a woken server holds everything back that
/// would tell people something before their sockets are there.
pub(crate) const PATIENCE: Duration = Duration::from_secs(3);

/// One sleep, as the socket's state and the note both name it. A socket is taken up only by the
/// very next server: with one in between, something may have been told that the socket missed.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Sleep {
    id: Uuid,
    /// The supervisor's count of starts, `SLIMM_SPACE_RUN`, when it keeps one.
    run: Option<u64>,
}

/// The order to leave a socket to the door. It goes the way of the events, behind them.
#[derive(Debug, Clone, Copy)]
pub struct Order {
    pub(crate) sleep: Sleep,
    /// How many durable events were sent before it, so how many the socket has heard.
    pub(crate) heard: u64,
}

/// Who a parked socket belongs to and what others were last told about them.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Standing {
    pub(crate) user: Uuid,
    pub(crate) device: Uuid,
    pub(crate) last_active_at: i64,
    pub(crate) is_told_idle: bool,
    /// Whether the app has another Space on its screen.
    #[serde(default)]
    pub(crate) is_elsewhere: bool,
    /// Whether others hold the person for elsewhere; a switch just before a sleep is not told yet.
    #[serde(default)]
    pub(crate) is_told_elsewhere: bool,
}

impl Standing {
    pub(crate) fn user_id(&self) -> UserId {
        UserId(self.user)
    }

    pub(crate) fn device_id(&self) -> DeviceId {
        DeviceId(self.device)
    }
}

static THIS_RUN: OnceLock<Option<u64>> = OnceLock::new();
/// The sleep this process woke from, if it did.
static WOKE_FROM: OnceLock<Sleep> = OnceLock::new();
/// How many durable events the server of before that sleep published in all, if its note says so.
static PUBLISHED_BEFORE: OnceLock<u64> = OnceLock::new();
static LEFT: Mutex<Vec<Standing>> = Mutex::new(Vec::new());

/// Names this process among the starts of its Space.
pub(super) fn begin(run: Option<u64>, woke_from: Option<Sleep>, published: Option<u64>) {
    let _ = THIS_RUN.set(run);
    if let Some(published) = published {
        let _ = PUBLISHED_BEFORE.set(published);
    }
    if let Some(sleep) = woke_from {
        let _ = WOKE_FROM.set(sleep);
    }
}

impl Sleep {
    pub(crate) fn new() -> Self {
        Self {
            id: Uuid::now_v7(),
            run: this_run(),
        }
    }

    /// Whether this process is the very next one after it.
    pub(crate) fn is_the_last(&self) -> bool {
        WOKE_FROM
            .get()
            .is_some_and(|last| self.precedes(last, this_run()))
    }

    fn precedes(&self, last: &Self, run: Option<u64>) -> bool {
        let is_next = match (self.run, run) {
            (Some(slept), Some(now)) => slept.checked_add(1) == Some(now),
            (None, None) => true,
            _ => false,
        };
        self == last && is_next
    }
}

fn this_run() -> Option<u64> {
    THIS_RUN.get().copied().flatten()
}

/// Whether a socket that had heard `heard` events when it was parked may have missed one that the
/// server still published after that. In doubt it has.
pub(crate) fn has_missed_some(heard: Option<u64>) -> bool {
    differ(heard, PUBLISHED_BEFORE.get().copied())
}

fn differ(heard: Option<u64>, published: Option<u64>) -> bool {
    heard.is_none() || heard != published
}

/// A socket has been left to the door.
pub(crate) fn left(standing: Standing) {
    LEFT.lock()
        .unwrap_or_else(PoisonError::into_inner)
        .push(standing);
}

/// What is left when every socket has gone.
pub(super) struct AllLeft {
    pub(super) parked: Vec<Standing>,
    /// Nothing was under way any more, so no event can follow a change that is stored already.
    pub(super) is_settled: bool,
}

/// Has every parkable socket left to the door. One that takes too long ends with the process,
/// which the door sees as a socket that broke.
pub(super) async fn leave_all(hub: &Hub, sleep: Sleep) -> AllLeft {
    hub.order_to_park(sleep);
    let settled = tokio::time::timeout(PATIENCE, work::settled()).await;
    if settled.is_err() {
        tracing::warn!("not every socket could be left to the front door in time");
    }
    AllLeft {
        parked: std::mem::take(&mut *LEFT.lock().unwrap_or_else(PoisonError::into_inner)),
        is_settled: settled.is_ok(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sleep(run: Option<u64>) -> Sleep {
        Sleep {
            id: Uuid::now_v7(),
            run,
        }
    }

    #[test]
    fn only_the_very_next_server_takes_a_socket_up() {
        let last = sleep(Some(6));
        assert!(last.precedes(&last, Some(7)));
        assert!(!last.precedes(&last, Some(8)), "one server ran in between");
        assert!(!last.precedes(&last, Some(6)));
        assert!(!last.precedes(&last, None), "the count was lost");
        assert!(!sleep(Some(6)).precedes(&last, Some(7)), "another sleep");
    }

    #[test]
    fn a_count_that_is_missing_or_another_one_means_that_something_was_missed() {
        assert!(!differ(Some(4), Some(4)));
        assert!(
            differ(Some(4), Some(5)),
            "stored after the socket was parked"
        );
        assert!(differ(Some(4), None), "the note does not say");
        assert!(differ(None, Some(4)), "the state does not say");
        assert!(differ(None, None));
    }

    #[test]
    fn without_a_count_the_note_alone_decides() {
        let last = sleep(None);
        assert!(last.precedes(&last, None));
        assert!(!last.precedes(&last, Some(1)));
        assert!(!sleep(None).precedes(&last, None));
    }
}
