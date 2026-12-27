// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A service that says 429 is left alone for as long as it wants, so nobody makes it worse.

use std::sync::atomic::{AtomicU64, Ordering};

use slimm_slack_signin::Busy;

use crate::service::Service;

/// Whatever a service says, somebody asks again after this long.
const LONGEST_S: u64 = 600;

/// Until when each service is left alone, in seconds since 1970.
#[derive(Default)]
pub struct Pauses {
    discord: AtomicU64,
    slack: AtomicU64,
}

impl Pauses {
    fn of(&self, service: Service) -> &AtomicU64 {
        match service {
            Service::Discord => &self.discord,
            Service::Slack => &self.slack,
        }
    }

    pub fn begin(&self, service: Service, Busy(seconds): Busy, now: u64) {
        let until = now + seconds.clamp(1, LONGEST_S);
        self.of(service).fetch_max(until, Ordering::Relaxed);
    }

    /// How many seconds are left.
    pub fn left(&self, service: Service, now: u64) -> Option<u64> {
        let until = self.of(service).load(Ordering::Relaxed);
        until.checked_sub(now).filter(|left| *left > 0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_pause_ends_by_itself_and_is_never_long() {
        let pauses = Pauses::default();
        let left = |service, now| pauses.left(service, now);
        assert_eq!(left(Service::Discord, 1000), None);
        pauses.begin(Service::Discord, Busy(90), 1000);
        assert_eq!(left(Service::Discord, 1000), Some(90));
        assert_eq!(left(Service::Discord, 1090), None);
        assert_eq!(left(Service::Slack, 1000), None);
        pauses.begin(Service::Discord, Busy(5), 1000);
        assert_eq!(left(Service::Discord, 1000), Some(90));
        pauses.begin(Service::Slack, Busy(u64::MAX), 1000);
        assert_eq!(left(Service::Slack, 1000), Some(LONGEST_S));
        pauses.begin(Service::Slack, Busy(0), 5000);
        assert_eq!(left(Service::Slack, 5000), Some(1));
    }
}
