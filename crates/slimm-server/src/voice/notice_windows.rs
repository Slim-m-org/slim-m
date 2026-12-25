// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The once-per-ten-minutes limit on voice activity notices (decision 0107).
//!
//! Ephemeral and keyed on the channel and the recipient, so one person's quiet window never
//! silences another's, and a restart forgetting it costs at most one extra notice.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard};

use uuid::Uuid;

use crate::ids::{ChannelId, UserId};

/// How long a recipient hears nothing more about a channel once told.
pub const NOTICE_WINDOW_MS: i64 = 10 * 60 * 1000;

/// How far ahead a stamp may lie and still hold: notice tasks read their clock before they race
/// to claim. A larger gap is a clock that stepped back.
const CLAIM_ORDER_SLACK_MS: i64 = 5_000;

/// Past this many windows, lapsed ones are swept on the next claim.
const PRUNE_ABOVE: usize = 4_096;

#[derive(Clone, Default)]
pub struct NoticeWindows {
    opened: Arc<Mutex<HashMap<(ChannelId, UserId), i64>>>,
}

impl NoticeWindows {
    fn lock(&self) -> MutexGuard<'_, HashMap<(ChannelId, UserId), i64>> {
        self.opened
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// Opens the window for `user` in `channel` at `now`, or `None` while one is still open.
    /// The returned stamp is what [`Self::release`] needs if nobody was actually told.
    pub fn claim(&self, channel: ChannelId, user: UserId, now: i64) -> Option<i64> {
        let mut opened = self.lock();
        if opened
            .get(&(channel, user))
            .is_some_and(|at| is_open(*at, now))
        {
            return None;
        }
        if opened.len() >= PRUNE_ABOVE {
            opened.retain(|_, at| is_open(*at, now));
        }
        opened.insert((channel, user), now);
        Some(now)
    }

    /// Gives back a window that told nobody, unless a later claim has reopened it since.
    pub fn release(&self, channel: ChannelId, user: UserId, claimed_at: i64) {
        let mut opened = self.lock();
        if opened.get(&(channel, user)) == Some(&claimed_at) {
            opened.remove(&(channel, user));
        }
    }

    /// The open windows, for the server that starts after a sleep.
    pub(crate) fn kept(&self, now: i64) -> Vec<(Uuid, Uuid, i64)> {
        let opened = self.lock();
        let open = opened.iter().filter(|(_, at)| is_open(**at, now));
        open.map(|((channel, user), at)| (channel.0, user.0, *at))
            .collect()
    }

    pub(crate) fn put_back(&self, windows: Vec<(Uuid, Uuid, i64)>) {
        let windows = windows.into_iter();
        let windows = windows.map(|(channel, user, at)| ((ChannelId(channel), UserId(user)), at));
        self.lock().extend(windows);
    }
}

fn is_open(opened_at: i64, now: i64) -> bool {
    (-CLAIM_ORDER_SLACK_MS..NOTICE_WINDOW_MS).contains(&(now - opened_at))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_window_goes_on_over_a_sleep() {
        let (channel, user) = (ChannelId::generate(), UserId::generate());
        let (before, after) = (NoticeWindows::default(), NoticeWindows::default());
        before.claim(channel, user, 0);
        after.put_back(before.kept(NOTICE_WINDOW_MS - 1));
        assert!(after.claim(channel, user, NOTICE_WINDOW_MS - 1).is_none());
        assert!(before.kept(NOTICE_WINDOW_MS).is_empty());
    }

    #[test]
    fn a_second_claim_inside_the_window_is_refused_then_reopens() {
        let windows = NoticeWindows::default();
        let (channel, user) = (ChannelId::generate(), UserId::generate());
        assert!(windows.claim(channel, user, 0).is_some());
        assert!(windows.claim(channel, user, NOTICE_WINDOW_MS - 1).is_none());
        assert!(windows.claim(channel, user, NOTICE_WINDOW_MS).is_some());
    }

    #[test]
    fn a_window_opened_before_a_clock_stepped_back_does_not_hold() {
        let windows = NoticeWindows::default();
        let (channel, user) = (ChannelId::generate(), UserId::generate());
        assert!(windows.claim(channel, user, 10_000_000).is_some());
        assert!(windows.claim(channel, user, 1_000).is_some());
    }

    #[test]
    fn a_claim_read_a_moment_before_the_one_that_won_is_refused() {
        let windows = NoticeWindows::default();
        let (channel, user) = (ChannelId::generate(), UserId::generate());
        assert!(windows.claim(channel, user, 1_000_050).is_some());
        assert!(windows.claim(channel, user, 1_000_000).is_none());
        assert!(
            windows
                .claim(channel, user, 1_000_049 + NOTICE_WINDOW_MS)
                .is_none(),
            "the refused claim moved the window"
        );
    }

    #[test]
    fn a_sweep_keeps_a_window_opened_a_moment_ahead() {
        let windows = NoticeWindows::default();
        let (channel, user) = (ChannelId::generate(), UserId::generate());
        assert!(windows.claim(channel, user, 1_000_050).is_some());
        for _ in 0..PRUNE_ABOVE {
            windows.claim(channel, UserId::generate(), 1_000_000);
        }
        assert!(windows.claim(channel, user, 1_000_100).is_none());
    }

    #[test]
    fn windows_are_per_channel_and_per_recipient() {
        let windows = NoticeWindows::default();
        let (a, b) = (ChannelId::generate(), ChannelId::generate());
        let (alice, bob) = (UserId::generate(), UserId::generate());
        assert!(windows.claim(a, alice, 0).is_some());
        assert!(windows.claim(a, bob, 1).is_some());
        assert!(windows.claim(b, alice, 1).is_some());
    }

    #[test]
    fn a_released_window_reopens_but_never_a_newer_one() {
        let windows = NoticeWindows::default();
        let (channel, user) = (ChannelId::generate(), UserId::generate());
        let first = windows.claim(channel, user, 0).expect("opens");
        windows.release(channel, user, first);
        let second = windows
            .claim(channel, user, 1)
            .expect("reopens after release");
        windows.release(channel, user, first);
        assert!(
            windows.claim(channel, user, 2).is_none(),
            "stale release is a no-op"
        );
        windows.release(channel, user, second);
        assert!(windows.claim(channel, user, 3).is_some());
    }
}
