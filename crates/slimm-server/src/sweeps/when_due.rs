// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A sweep that sleeps over the ticks that have nothing to do (docs/dependencies.md, "An idle server").
//!
//! It runs on the same ticks as [`super::spawn_sweep`], so nothing happens later than it did when
//! every tick was looked at.

use std::future::Future;
use std::time::Duration;

use tokio::time::Instant;

use crate::alarm::Alarm;

#[cfg(test)]
mod tests;

/// Due times are wall clock and the sleep is not, so a clock that jumps is met again this soon.
const LONGEST_SLEEP: Duration = Duration::from_secs(60);
/// With nothing to do at all, only the alarm matters; this bounds what a forgotten one could cost.
const NOTHING_TO_DO_SLEEP: Duration = Duration::from_secs(10 * 60);
/// The wall clock and the timer may disagree by a little; waking early would cost a whole tick.
const NOT_EARLY: Duration = Duration::from_millis(5);

/// The ticks of one sweep: every `every` from `first`.
#[derive(Clone, Copy)]
pub(crate) struct Ticks {
    first: Instant,
    every: Duration,
}

impl Ticks {
    pub(crate) fn after(first_after: Duration, every: Duration) -> Self {
        Self {
            first: Instant::now() + first_after,
            every,
        }
    }

    /// The first tick that is not before `at`.
    fn at_or_after(self, at: Instant) -> Instant {
        let since = at.saturating_duration_since(self.first).as_nanos();
        let ticks = since.div_ceil(self.every.as_nanos());
        let nanos = ticks.saturating_mul(self.every.as_nanos());
        self.first + Duration::from_nanos(u64::try_from(nanos).unwrap_or(u64::MAX))
    }

    /// The tick to run at for work that is `due` in that long.
    fn for_work(self, due: Option<Duration>) -> Instant {
        let wait = due.map_or(NOTHING_TO_DO_SLEEP, |due| {
            (due + NOT_EARLY).min(LONGEST_SLEEP)
        });
        self.at_or_after(Instant::now() + wait)
    }
}

/// How long until a wall clock time in milliseconds.
pub(crate) fn until(at_ms: i64) -> Duration {
    Duration::from_millis(u64::try_from(at_ms - crate::store::now_ms()).unwrap_or(0))
}

/// What a store that could say when work is due makes of it: a failed look is work now, as before.
pub(crate) fn due_at(next: anyhow::Result<Option<i64>>) -> Option<Duration> {
    match next {
        Ok(next) => next.map(until),
        Err(err) => {
            tracing::warn!(error = %err, "could not look up when a sweep is due");
            Some(Duration::ZERO)
        }
    }
}

/// Runs `pass` on the ticks that have work. `due` answers how long until there is some, `None` when
/// there is none; `alarm` is rung by whoever adds some, so `due` is asked again.
pub(crate) fn spawn_when_due<D, DF, F, Fut>(ticks: Ticks, alarm: Alarm, due: D, pass: F)
where
    D: Fn() -> DF + Send + 'static,
    DF: Future<Output = Option<Duration>> + Send,
    F: Fn() -> Fut + Send + 'static,
    Fut: Future<Output = ()> + Send,
{
    crate::blocking::detached(async move {
        loop {
            let mut at = ticks.for_work(due().await);
            loop {
                tokio::select! {
                    () = tokio::time::sleep_until(at) => break,
                    () = alarm.rung() => {
                        if let Some(sooner) = due().await {
                            at = at.min(ticks.for_work(Some(sooner)));
                        }
                    }
                }
            }
            let _pass = crate::sleep::work::pass().await;
            pass().await;
        }
    });
}

/// [`spawn_when_due`] for work held in memory, which is either there or not.
pub(crate) fn spawn_while_busy<B, F, Fut>(every: Duration, alarm: Alarm, busy: B, pass: F)
where
    B: Fn() -> bool + Send + 'static,
    F: Fn() -> Fut + Send + 'static,
    Fut: Future<Output = ()> + Send,
{
    let due = move || std::future::ready(busy().then_some(Duration::ZERO));
    spawn_when_due(Ticks::after(every, every), alarm, due, pass);
}
