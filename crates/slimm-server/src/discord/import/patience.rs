// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whether Discord lets the copy wait, for whoever looks at it meanwhile.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde::{Deserialize, Serialize};
use tokio::time::Instant;

/// Shorter rests are everyday, and telling of them would only flicker.
const WORTH_TELLING: Duration = Duration::from_secs(10);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WaitingFor {
    /// It does not answer.
    Away,
    /// It asked for a rest.
    Busy,
}

#[derive(Default)]
struct Held {
    away: usize,
    busy: usize,
    /// When Discord last gave something, or the waiting began.
    since: Option<Instant>,
}

#[derive(Default)]
pub(super) struct Patience(Mutex<Held>);

impl Patience {
    /// Discord gave something, so whoever else waits does not hold up the copy.
    pub fn heard(&self) {
        self.held().since = Some(Instant::now());
    }

    /// Somebody waits until the answer is dropped.
    pub fn wait(self: &Arc<Self>, why: WaitingFor) -> Waiting {
        let mut held = self.held();
        if held.away + held.busy == 0 {
            held.since = Some(Instant::now());
        }
        *held.of(why) += 1;
        Waiting(self.clone(), why)
    }

    /// What nothing came for lately, if somebody waits.
    pub fn told(&self) -> Option<WaitingFor> {
        let held = self.held();
        let is_long = held.since.is_some_and(|at| at.elapsed() >= WORTH_TELLING);
        match (held.away, held.busy) {
            _ if !is_long => None,
            (0, 0) => None,
            (0, _) => Some(WaitingFor::Busy),
            _ => Some(WaitingFor::Away),
        }
    }

    fn held(&self) -> std::sync::MutexGuard<'_, Held> {
        self.0.lock().expect("nothing panics under this lock")
    }
}

impl Held {
    fn of(&mut self, why: WaitingFor) -> &mut usize {
        match why {
            WaitingFor::Away => &mut self.away,
            WaitingFor::Busy => &mut self.busy,
        }
    }
}

pub(super) struct Waiting(Arc<Patience>, WaitingFor);

impl Drop for Waiting {
    fn drop(&mut self) {
        *self.0.held().of(self.1) -= 1;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test(start_paused = true)]
    async fn only_a_long_wait_without_any_answer_is_told() {
        let patience = Arc::new(Patience::default());
        let away = patience.wait(WaitingFor::Away);
        assert_eq!(patience.told(), None, "it only began");
        tokio::time::advance(WORTH_TELLING).await;
        assert_eq!(patience.told(), Some(WaitingFor::Away));

        patience.heard();
        assert_eq!(patience.told(), None, "another channel goes on");
        tokio::time::advance(WORTH_TELLING).await;
        let busy = patience.wait(WaitingFor::Busy);
        drop(away);
        assert_eq!(patience.told(), Some(WaitingFor::Busy));

        drop(busy);
        assert_eq!(patience.told(), None, "nobody waits");
    }
}
