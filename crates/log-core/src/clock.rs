// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Time for waiting. It has nothing to do with the time of day, which can be set.

use std::ops::Add;

use crate::Millis;

/// Milliseconds since some fixed moment of this process, from a clock that never goes back and is
/// never set (`Instant`, `CLOCK_MONOTONIC`). Comparable only within one process.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Default)]
pub struct Moment(u64);

impl Moment {
    pub fn from_ms(ms: u64) -> Self {
        Self(ms)
    }

    /// How long ago `earlier` was; 0 if it was not earlier.
    pub fn since(self, earlier: Self) -> Millis {
        let passed = self.0.saturating_sub(earlier.0);
        passed.try_into().unwrap_or(Millis::MAX)
    }
}

impl Add<Millis> for Moment {
    type Output = Self;

    fn add(self, wait: Millis) -> Self {
        Self(self.0.saturating_add(wait.max(0).unsigned_abs()))
    }
}
