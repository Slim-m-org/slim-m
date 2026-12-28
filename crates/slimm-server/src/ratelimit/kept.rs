// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What callers have used up, carried over a sleep, so that a short one gives nobody a full budget.

use std::sync::PoisonError;
use std::time::Instant;

use serde::{Deserialize, Serialize};

use super::{Bucket, Class, RateLimiter};
use crate::store::now_ms;

/// One bucket that was not full.
#[derive(Debug, Serialize, Deserialize)]
pub(crate) struct KeptBudget {
    class: String,
    key: String,
    /// What was left at `at`.
    tokens: f64,
    at: i64,
}

impl RateLimiter {
    pub(crate) fn kept(&self) -> Vec<KeptBudget> {
        let (now, at) = (Instant::now(), now_ms());
        let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let used = state.buckets.iter().filter_map(|((class, key), bucket)| {
            let (_, refill) = class.budget();
            (!bucket.has_refilled(*class, now)).then(|| KeptBudget {
                class: class.label().to_owned(),
                key: key.clone(),
                tokens: bucket.tokens + now.duration_since(bucket.last).as_secs_f64() * refill,
                at,
            })
        });
        used.collect()
    }

    pub(crate) fn put_back(&self, budgets: Vec<KeptBudget>, at: i64) {
        let last = Instant::now();
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        for budget in budgets {
            let mut classes = Class::ALL.iter();
            let Some(&class) = classes.find(|class| class.label() == budget.class) else {
                continue;
            };
            let (burst, refill) = class.budget();
            let slept = at.saturating_sub(budget.at).max(0) as f64 / 1000.0;
            let tokens = budget.tokens + slept * refill;
            if tokens < burst {
                let bucket = Bucket { tokens, last };
                state.buckets.insert((class, budget.key), bucket);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_sleep_refills_as_much_as_being_awake() {
        let before = RateLimiter::new();
        for _ in 0..3 {
            assert!(before.check(Class::SignInAlert, "ann"));
        }
        assert!(!before.check(Class::SignInAlert, "ann"));

        let after = |slept: i64| {
            let limiter = RateLimiter::new();
            limiter.put_back(before.kept(), now_ms() + slept);
            limiter
        };
        let soon = after(60_000);
        assert!(!soon.check(Class::SignInAlert, "ann"));
        assert!(soon.check(Class::SignInAlert, "ben"));
        let later = after(601_000);
        assert!(later.check(Class::SignInAlert, "ann"));
        assert!(!later.check(Class::SignInAlert, "ann"));
        assert_eq!(after(3_600_000).tracked(), 0);
        assert_eq!(after(-3_600_000).tracked(), 1, "a clock that was set back");
    }
}
