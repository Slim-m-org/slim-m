// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The per-connection frame budget: a page may send a steady 60 frames a second and a burst of 120.

use std::time::Instant;

const PER_SECOND: f64 = 60.0;
const BURST: f64 = 120.0;
/// `load` and `save` reach the database, so they have a smaller budget of their own.
const SAVES_PER_SECOND: f64 = 1.0;
const SAVES_BURST: f64 = 10.0;
/// `store` requests are smaller pieces of the same work, so there may be more of them.
const STORE_PER_SECOND: f64 = 5.0;
const STORE_BURST: f64 = 40.0;

pub(super) struct Bucket {
    tokens: f64,
    at: Instant,
    per_second: f64,
    burst: f64,
}

impl Bucket {
    pub(super) fn new(now: Instant) -> Self {
        Self::of(now, PER_SECOND, BURST)
    }

    /// The budget for `load` and `save`.
    pub(super) fn saves(now: Instant) -> Self {
        Self::of(now, SAVES_PER_SECOND, SAVES_BURST)
    }

    /// The budget for `store` requests.
    pub(super) fn store(now: Instant) -> Self {
        Self::of(now, STORE_PER_SECOND, STORE_BURST)
    }

    fn of(now: Instant, per_second: f64, burst: f64) -> Self {
        Self {
            tokens: burst,
            at: now,
            per_second,
            burst,
        }
    }

    /// Spends one frame's worth; false when the connection is sending faster than allowed.
    pub(super) fn take(&mut self, now: Instant) -> bool {
        let gained = now.saturating_duration_since(self.at).as_secs_f64() * self.per_second;
        self.tokens = (self.tokens + gained).min(self.burst);
        self.at = now;
        if self.tokens < 1.0 {
            return false;
        }
        self.tokens -= 1.0;
        true
    }
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use super::*;

    #[test]
    fn a_burst_is_allowed_then_the_rate_holds() {
        let start = Instant::now();
        let mut bucket = Bucket::new(start);
        assert!((0..120).all(|_| bucket.take(start)));
        assert!(!bucket.take(start));
        let later = start + Duration::from_millis(100);
        assert!((0..6).all(|_| bucket.take(later)));
        assert!(!bucket.take(later));
    }
}
