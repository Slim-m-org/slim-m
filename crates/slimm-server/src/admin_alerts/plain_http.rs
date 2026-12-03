// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Remembers when a non-local caller last reached the server over plain http, so the monitor
//! can hold an admin alert open while it keeps happening and the log line stays rate limited.

use std::sync::atomic::{AtomicI64, Ordering};

/// The alert stays open this long after the last plain-http request.
pub const ALERT_WINDOW_MS: i64 = 15 * 60 * 1000;

/// The log warning repeats at most this often.
pub const LOG_INTERVAL_MS: i64 = 10 * 60 * 1000;

/// The process-wide sighting the request middleware writes and the monitor reads.
pub static SIGHTING: PlainHttpWatch = PlainHttpWatch::new();

#[derive(Debug)]
pub struct PlainHttpWatch {
    last_seen_ms: AtomicI64,
    last_logged_ms: AtomicI64,
}

impl PlainHttpWatch {
    pub const fn new() -> Self {
        Self {
            last_seen_ms: AtomicI64::new(i64::MIN),
            last_logged_ms: AtomicI64::new(i64::MIN),
        }
    }

    /// Notes a plain-http request; true when the caller should log it now.
    pub fn record(&self, now_ms: i64) -> bool {
        self.last_seen_ms.store(now_ms, Ordering::Relaxed);
        let last = self.last_logged_ms.load(Ordering::Relaxed);
        let due = last == i64::MIN || now_ms.saturating_sub(last) >= LOG_INTERVAL_MS;
        due && self
            .last_logged_ms
            .compare_exchange(last, now_ms, Ordering::Relaxed, Ordering::Relaxed)
            .is_ok()
    }

    /// The alert text while a plain-http request was seen inside [`ALERT_WINDOW_MS`].
    pub fn problem(&self, now_ms: i64) -> Option<String> {
        let seen = self.last_seen_ms.load(Ordering::Relaxed);
        (seen != i64::MIN && now_ms.saturating_sub(seen) < ALERT_WINDOW_MS).then(|| {
            "Members are reaching this server over plain http from outside your network, so \
             passwords and messages cross the internet unencrypted. Serve it over https through \
             a reverse proxy and set SLIMM_TRUST_PROXY_HOPS."
                .to_owned()
        })
    }
}

impl Default for PlainHttpWatch {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_alert_opens_on_a_sighting_and_lapses_after_the_window() {
        let watch = PlainHttpWatch::new();
        assert!(watch.problem(0).is_none());
        watch.record(1_000);
        assert!(watch.problem(1_000 + ALERT_WINDOW_MS - 1).is_some());
        assert!(watch.problem(1_000 + ALERT_WINDOW_MS).is_none());
    }

    #[test]
    fn logging_is_rate_limited() {
        let watch = PlainHttpWatch::new();
        assert!(watch.record(5));
        assert!(!watch.record(6));
        assert!(!watch.record(5 + LOG_INTERVAL_MS - 1));
        assert!(watch.record(5 + LOG_INTERVAL_MS));
    }
}
