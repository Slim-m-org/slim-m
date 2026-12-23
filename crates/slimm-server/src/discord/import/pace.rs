// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How many files are fetched at once: one more while all goes well, half when Discord refuses.
//! Its file store has no documented limit, so this finds out and keeps to it.

use std::time::Duration;

use tokio::time::Instant;

/// So many at once went well with the real Discord.
const FIRST: usize = 8;
const MOST: usize = 16;
/// Fetches in a row that have to go well before there is one more at once.
const CLEAN_RUN: usize = 32;
/// Refusals without a single file between them before the copy rests, once all messages are read.
const REFUSED_FOR_GOOD: u32 = 20;

pub(super) struct Pace {
    at_once: usize,
    clean: usize,
    refused: u32,
    /// What began before this belongs to a trouble that was answered already.
    slowed_at: Option<Instant>,
    not_before: Option<Instant>,
}

impl Default for Pace {
    fn default() -> Self {
        Self {
            at_once: FIRST,
            clean: 0,
            refused: 0,
            slowed_at: None,
            not_before: None,
        }
    }
}

impl Pace {
    pub fn at_once(&self) -> usize {
        self.at_once
    }

    /// When the next one may begin, if Discord asked to wait.
    pub fn wait(&self) -> Option<Instant> {
        self.not_before.filter(|until| *until > Instant::now())
    }

    /// Whether Discord refuses everything, however slowly it is asked.
    pub fn is_shut_out(&self) -> bool {
        self.refused >= REFUSED_FOR_GOOD
    }

    pub fn went_well(&mut self) {
        self.refused = 0;
        self.clean += 1;
        if self.clean >= CLEAN_RUN {
            self.clean = 0;
            self.at_once = (self.at_once + 1).min(MOST);
        }
    }

    /// A fetch that `began` then was refused, for as long as Discord said.
    pub fn refused(&mut self, began: Instant, wait: Duration) {
        let until = Instant::now() + wait;
        self.not_before = self.not_before.max(Some(until));
        if self.slow_down(began) {
            self.refused += 1;
        }
    }

    /// A fetch that `began` then got no answer or broke off. Half at once, but only once for all
    /// that went on together: whether it did.
    pub fn slow_down(&mut self, began: Instant) -> bool {
        self.clean = 0;
        if self.slowed_at.is_some_and(|at| began <= at) {
            return false;
        }
        self.slowed_at = Some(Instant::now());
        self.at_once = (self.at_once / 2).max(1);
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SECOND: Duration = Duration::from_secs(1);

    #[tokio::test(start_paused = true)]
    async fn it_grows_to_a_bound_while_all_goes_well() {
        let mut pace = Pace::default();
        (0..CLEAN_RUN - 1).for_each(|_| pace.went_well());
        assert_eq!(pace.at_once(), FIRST);
        pace.went_well();
        assert_eq!(pace.at_once(), FIRST + 1);
        (0..CLEAN_RUN * 100).for_each(|_| pace.went_well());
        assert_eq!(pace.at_once(), MOST);
    }

    #[tokio::test(start_paused = true)]
    async fn refusals_of_one_moment_halve_it_once_and_are_waited_for() {
        let mut pace = Pace::default();
        let began = Instant::now();
        tokio::time::advance(SECOND).await;
        pace.refused(began, 3 * SECOND);
        pace.refused(began, 2 * SECOND);
        assert_eq!(pace.at_once(), FIRST / 2);
        assert_eq!(pace.wait(), Some(Instant::now() + 3 * SECOND));
        tokio::time::advance(3 * SECOND).await;
        assert_eq!(pace.wait(), None);
        let began = Instant::now();
        tokio::time::advance(SECOND).await;
        assert!(pace.slow_down(began));
        assert_eq!((pace.at_once(), pace.wait()), (FIRST / 4, None));
    }

    #[tokio::test(start_paused = true)]
    async fn it_gives_up_only_when_nothing_comes_through() {
        let mut pace = Pace::default();
        for n in 0..REFUSED_FOR_GOOD * 2 {
            if n == REFUSED_FOR_GOOD / 2 {
                pace.went_well();
            }
            assert_eq!(pace.is_shut_out(), n >= REFUSED_FOR_GOOD * 3 / 2, "{n}");
            tokio::time::advance(SECOND).await;
            pace.refused(Instant::now(), SECOND);
            assert!(pace.at_once() >= 1);
        }
    }
}
