// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What all hook runs for one message or one permission check may use together:
//! the modules' own work, counted in fuel, and an outer wall clock limit so the
//! member never waits for ever. Both grow with the number of runs, up to a cap.

use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

use super::HOOK_FUEL;

/// Full-length runs one message may pay for, however many texts it carries.
const MAX_FULL_RUNS: u64 = 20;
/// The outer limit when there is one run: room for that run to wait for a slot or reach its own limit.
const WALL: Duration = Duration::from_secs(3);
/// Added to the outer limit for each further run.
const WALL_PER_FURTHER_RUN: Duration = Duration::from_millis(250);
/// The longest hooks may hold up one message, however many texts it carries.
const MAX_WALL: Duration = Duration::from_secs(10);

pub(super) struct Budget {
    fuel: u64,
    /// Fuel burned so far, added to by each run as it ends.
    pub(super) spent: AtomicU64,
    wall: Duration,
    started: Instant,
}

impl Budget {
    /// The budget for `runs` hook runs, its clock already running.
    pub(super) fn for_runs(runs: usize) -> Self {
        let runs = u32::try_from(runs).unwrap_or(u32::MAX).max(1);
        Self {
            fuel: HOOK_FUEL * u64::from(runs).min(MAX_FULL_RUNS),
            spent: AtomicU64::new(0),
            wall: WALL_PER_FURTHER_RUN
                .saturating_mul(runs - 1)
                .saturating_add(WALL)
                .min(MAX_WALL),
            started: Instant::now(),
        }
    }

    /// How long the next run may take, or which limit is used up.
    pub(super) fn left(&self) -> Result<Duration, &'static str> {
        if self.spent.load(Ordering::Relaxed) >= self.fuel {
            return Err("the message's fuel budget is used up");
        }
        match self.wall.saturating_sub(self.started.elapsed()) {
            Duration::ZERO => Err(OUT_OF_WALL),
            left => Ok(left),
        }
    }
}

/// Why a run was given up on when the message's outer limit passed.
pub(super) const OUT_OF_WALL: &str = "the message's wall clock limit passed";

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_budget_grows_with_the_number_of_runs_up_to_the_cap() {
        let of = |runs| {
            let budget = Budget::for_runs(runs);
            (budget.fuel / HOOK_FUEL, budget.wall.as_millis())
        };
        assert_eq!(of(0), (1, 3_000));
        assert_eq!(of(1), (1, 3_000));
        assert_eq!(of(5), (5, 4_000));
        assert_eq!(of(20), (20, 7_750));
        assert_eq!(of(usize::MAX), (20, 10_000));
    }

    #[test]
    fn a_used_up_budget_names_its_limit() {
        let mut budget = Budget::for_runs(2);
        budget.spent.fetch_add(HOOK_FUEL, Ordering::Relaxed);
        assert!(budget.left().is_ok(), "one full run leaves the other's");
        budget.spent.fetch_add(HOOK_FUEL, Ordering::Relaxed);
        assert!(budget.left().unwrap_err().contains("fuel"));
        budget.spent = AtomicU64::new(0);
        budget.wall = Duration::ZERO;
        assert!(budget.left().unwrap_err().contains("wall clock"));
    }
}
