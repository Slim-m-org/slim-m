// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the log gets: how many visits ended how. Never who, from where or for which Space.

use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

pub const EVERY: Duration = Duration::from_secs(600);

#[derive(Default)]
pub struct Tally {
    pub asked: AtomicU64,
    pub proven: AtomicU64,
    pub cancelled: AtomicU64,
    pub refused: AtomicU64,
    pub limited: AtomicU64,
    pub failed: AtomicU64,
    /// Asked for a service that is switched off.
    pub off: AtomicU64,
    /// Asked for a service that wants no questions for a while.
    pub paused: AtomicU64,
}

pub fn count(one: &AtomicU64) {
    one.fetch_add(1, Ordering::Relaxed);
}

impl Tally {
    /// The numbers since the last time; they start again from nothing.
    fn take(&self) -> [u64; 8] {
        [
            &self.asked,
            &self.proven,
            &self.cancelled,
            &self.refused,
            &self.limited,
            &self.failed,
            &self.off,
            &self.paused,
        ]
        .map(|one| one.swap(0, Ordering::Relaxed))
    }

    pub fn write(&self) {
        let numbers = self.take();
        if numbers == [0; 8] {
            return;
        }
        let [
            asked,
            proven,
            cancelled,
            refused,
            limited,
            failed,
            off,
            paused,
        ] = numbers;
        tracing::info!(
            asked, proven, cancelled, refused, limited, failed, off, paused, "visits"
        );
    }
}
