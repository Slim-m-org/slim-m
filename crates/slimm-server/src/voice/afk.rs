// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! When each tracked call member last spoke, for the AFK sweep.
//!
//! The SFU never tells the server who is speaking (active speakers go to clients only), so a
//! client reports it: a quiet report when it joins, repeated about every minute, which starts the
//! tracking, and a speaking one while it is speaking.
//! A session that never reported, such as an older client or a bot, is never tracked and so
//! never moved: silence is only judged for clients that said they would report speech.
//!
//! Ephemeral like its siblings: a restart forgets it and the next quiet report starts the clock again.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use crate::alarm::Alarm;
use crate::ids::{ChannelId, UserId};

#[derive(Clone, Default)]
pub struct AfkTracker {
    last_spoke: Arc<Mutex<HashMap<(UserId, ChannelId), Instant>>>,
    alarm: Alarm,
}

impl AfkTracker {
    fn lock(&self) -> MutexGuard<'_, HashMap<(UserId, ChannelId), Instant>> {
        self.last_spoke
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// Rung by a report, for the sweep that sleeps while nobody is tracked.
    pub(crate) fn alarm(&self) -> &Alarm {
        &self.alarm
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.lock().is_empty()
    }

    /// A report from the call member; `speaking` resets the clock, a quiet one only starts it.
    pub fn report_at(&self, user: UserId, channel: ChannelId, speaking: bool, now: Instant) {
        let mut tracked = self.lock();
        if speaking {
            tracked.insert((user, channel), now);
        } else {
            tracked.entry((user, channel)).or_insert(now);
        }
        drop(tracked);
        self.alarm.ring();
    }

    pub fn report(&self, user: UserId, channel: ChannelId, speaking: bool) {
        self.report_at(user, channel, speaking, Instant::now());
    }

    /// Restarts the clock of a member who is not silent in the way that counts, such as one sharing.
    pub fn touch_at(&self, user: UserId, channel: ChannelId, now: Instant) {
        if let Some(at) = self.lock().get_mut(&(user, channel)) {
            *at = now;
        }
    }

    /// Stops tracking, for a member who left, was acted on, or when the timeout is off.
    pub fn forget(&self, user: UserId, channel: ChannelId) {
        self.lock().remove(&(user, channel));
    }

    /// Every tracked `(user, channel)` and when it last spoke.
    pub fn tracked(&self) -> Vec<(UserId, ChannelId, Instant)> {
        self.lock()
            .iter()
            .map(|(&(user, channel), &at)| (user, channel, at))
            .collect()
    }

    /// Those silent for longer than `timeout` as of `now`.
    pub fn overdue_at(&self, timeout: Duration, now: Instant) -> Vec<(UserId, ChannelId)> {
        self.lock()
            .iter()
            .filter(|(_, at)| now.saturating_duration_since(**at) > timeout)
            .map(|(&(user, channel), _)| (user, channel))
            .collect()
    }

    pub fn clear(&self) {
        self.lock().clear();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn silence_past_the_timeout_is_overdue_and_speaking_resets_it() {
        let tracker = AfkTracker::default();
        let (user, channel) = (UserId::generate(), ChannelId::generate());
        let start = Instant::now();
        tracker.report_at(user, channel, false, start);
        let minute = Duration::from_secs(60);
        assert!(tracker.overdue_at(minute, start + minute).is_empty());
        assert_eq!(
            tracker.overdue_at(minute, start + minute + Duration::from_secs(1)),
            vec![(user, channel)]
        );
        tracker.report_at(user, channel, true, start + minute);
        assert!(
            tracker
                .overdue_at(minute, start + minute + Duration::from_secs(30))
                .is_empty()
        );
    }

    #[test]
    fn a_quiet_report_never_resets_a_running_clock() {
        let tracker = AfkTracker::default();
        let (user, channel) = (UserId::generate(), ChannelId::generate());
        let start = Instant::now();
        tracker.report_at(user, channel, false, start);
        tracker.report_at(user, channel, false, start + Duration::from_secs(50));
        assert_eq!(
            tracker.overdue_at(Duration::from_secs(60), start + Duration::from_secs(61)),
            vec![(user, channel)]
        );
    }

    #[test]
    fn a_member_who_never_reported_is_never_tracked() {
        let tracker = AfkTracker::default();
        tracker.touch_at(UserId::generate(), ChannelId::generate(), Instant::now());
        assert!(tracker.tracked().is_empty());
    }
}
