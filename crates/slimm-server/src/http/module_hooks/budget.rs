// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the hook runs for one action may use: each module its own work, counted
//! in fuel, and all of them together an outer wall clock limit, so the member
//! never waits for ever. Both grow with the number of runs, up to a cap.

use std::collections::HashMap;
use std::time::{Duration, Instant};

use super::HOOK_FUEL;

/// Full-length runs one module may use up on one message, however many texts it carries.
const MAX_FULL_RUNS: u64 = 20;
/// The outer limit when there is one run: room for that run to wait for a slot or reach its own limit.
const WALL: Duration = Duration::from_secs(3);
/// Added to the outer limit for each further run.
const WALL_PER_FURTHER_RUN: Duration = Duration::from_millis(250);
/// The longest hooks may hold up one message, however many texts it carries.
const MAX_WALL: Duration = Duration::from_secs(10);

/// Why a module's hooks are passed over once its share of fuel is gone.
pub(super) const OUT_OF_FUEL: &str = "the module used up its fuel for this message";
/// Why a run was given up on when the outer limit passed.
pub(super) const OUT_OF_WALL: &str = "the message's wall clock limit passed";

pub(super) struct Budget {
    /// The fuel each module has left; one module's use never takes another's.
    fuel: HashMap<String, u64>,
    wall: Duration,
    /// Whether the message needs more runs than the wall clock limit grows with.
    wall_capped: bool,
    started: Instant,
}

impl Budget {
    /// The budget for `runs`, the module and the number of times each hook may run, its clock already running.
    pub(super) fn for_runs<'m>(runs: impl IntoIterator<Item = (&'m str, usize)>) -> Self {
        let mut each: HashMap<String, u64> = HashMap::new();
        for (module, times) in runs {
            let count = each.entry(module.to_owned()).or_default();
            *count = count.saturating_add(times as u64);
        }
        let all = each.values().fold(0u64, |sum, n| sum.saturating_add(*n));
        let further = u32::try_from(all.saturating_sub(1)).unwrap_or(u32::MAX);
        let fuel = |runs: u64| HOOK_FUEL * runs.clamp(1, MAX_FULL_RUNS);
        let wall = WALL_PER_FURTHER_RUN
            .saturating_mul(further)
            .saturating_add(WALL);
        Self {
            fuel: each.into_iter().map(|(m, runs)| (m, fuel(runs))).collect(),
            wall: wall.min(MAX_WALL),
            wall_capped: wall > MAX_WALL,
            started: Instant::now(),
        }
    }

    /// How long the next run of `module` may take, or which limit is used up.
    pub(super) fn left(&self, module: &str) -> Result<Duration, &'static str> {
        if self.fuel.get(module).is_none_or(|left| *left == 0) {
            return Err(OUT_OF_FUEL);
        }
        match self.wall.saturating_sub(self.started.elapsed()) {
            Duration::ZERO => Err(OUT_OF_WALL),
            left => Ok(left),
        }
    }

    /// Whether `module`, with `runs` to make on each text, has to look at all remaining texts at
    /// once now, so that it still can. Never so for a message whose every run fits in the budget.
    pub(super) fn nearly_spent(&self, module: &str, runs: usize) -> bool {
        let two_texts = HOOK_FUEL.saturating_mul(2).saturating_mul(runs as u64);
        let fuel = self.fuel.get(module).copied().unwrap_or(0);
        let left = self.wall.saturating_sub(self.started.elapsed());
        fuel < two_texts || (self.wall_capped && left < WALL)
    }

    /// Whether `limit` was reached because the message holds so much, and not because the machine
    /// was slow: fuel always is, since a message of up to [`MAX_FULL_RUNS`] runs has enough for each.
    pub(super) fn is_the_messages_doing(&self, limit: &str) -> bool {
        limit == OUT_OF_FUEL || self.wall_capped
    }

    /// Takes the fuel a run of `module` burned off that module's share.
    pub(super) fn charge(&mut self, module: &str, burned: u64) {
        if let Some(left) = self.fuel.get_mut(module) {
            *left = left.saturating_sub(burned);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_budget_grows_with_the_number_of_runs_up_to_the_cap() {
        let of = |runs| {
            let budget = Budget::for_runs([("a", runs)]);
            (budget.fuel["a"] / HOOK_FUEL, budget.wall.as_millis())
        };
        assert_eq!(of(0), (1, 3_000));
        assert_eq!(of(1), (1, 3_000));
        assert_eq!(of(5), (5, 4_000));
        assert_eq!(of(20), (20, 7_750));
        assert_eq!(of(usize::MAX), (20, 10_000));
    }

    #[test]
    fn a_module_spends_only_its_own_fuel_and_they_share_the_wall_clock() {
        let mut budget = Budget::for_runs([("a", 1), ("b", 2), ("a", 1)]);
        assert_eq!(budget.wall.as_millis(), 3_750);
        budget.charge("a", HOOK_FUEL);
        assert!(budget.left("a").is_ok(), "one full run leaves the other's");
        budget.charge("a", 2 * HOOK_FUEL);
        assert_eq!(budget.left("a"), Err(OUT_OF_FUEL));
        assert!(budget.left("b").is_ok(), "another module's share is whole");
        budget.wall = Duration::ZERO;
        assert_eq!(budget.left("b"), Err(OUT_OF_WALL));
    }

    #[test]
    fn a_message_that_fits_never_has_its_last_texts_looked_at_together() {
        for texts in 1..=9 {
            let mut budget = Budget::for_runs([("a", 1), ("a", texts), ("a", texts)]);
            budget.charge("a", HOOK_FUEL);
            for _ in 1..texts {
                assert!(!budget.nearly_spent("a", 2), "{texts} texts");
                budget.charge("a", 2 * HOOK_FUEL);
            }
            assert!(budget.left("a").is_ok());
        }
    }

    #[test]
    fn a_message_past_the_caps_looks_at_the_rest_while_it_still_can() {
        let mut budget = Budget::for_runs([("a", 40)]);
        budget.charge("a", 18 * HOOK_FUEL);
        assert!(!budget.nearly_spent("a", 1));
        budget.charge("a", 1);
        assert!(budget.nearly_spent("a", 1));

        let mut slow = Budget::for_runs([("a", 40)]);
        slow.wall = WALL;
        assert!(slow.nearly_spent("a", 1));
        assert!(slow.is_the_messages_doing(OUT_OF_WALL));
        let mut short = Budget::for_runs([("a", 9)]);
        short.wall = WALL;
        assert!(!short.nearly_spent("a", 1));
        assert!(!short.is_the_messages_doing(OUT_OF_WALL));
    }
}
