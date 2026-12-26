// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Tells the operator which setting opens an address that was refused. Whoever asked for it
//! learns no address, and a member who repeats a link cannot fill the log.

use std::net::IpAddr;
use std::sync::Mutex;
use std::time::{Duration, Instant};

const QUIET: Duration = Duration::from_secs(10 * 60);

/// When a refusal was told last.
pub(super) struct RefusalLog(Mutex<Option<Instant>>);

impl RefusalLog {
    pub(super) const fn new() -> Self {
        Self(Mutex::new(None))
    }

    pub(super) fn tell(&self, ip: IpAddr, setting: &str, what: &str) {
        if self.is_due(Instant::now()) {
            tracing::warn!(%ip, setting, "{what}; the setting can name it as an exception");
        }
    }

    fn is_due(&self, now: Instant) -> bool {
        let mut last = self
            .0
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let due = last.is_none_or(|last| now.duration_since(last) >= QUIET);
        if due {
            *last = Some(now);
        }
        due
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn many_refusals_in_a_row_are_told_once() {
        let (log, start) = (RefusalLog::new(), Instant::now());
        assert!(log.is_due(start));
        assert!(!log.is_due(start + QUIET / 2));
        assert!(log.is_due(start + QUIET));
        assert!(!log.is_due(start + QUIET));
    }
}
