// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whose hand is up in which call and since when, kept only so that somebody whose connection
//! drops gets their place back. The hand everybody sees is the SFU's participant attribute, so a
//! restart loses the places and never the hands.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use crate::ids::{ChannelId, UserId};

/// How long after its owner's last sign of life a hand keeps its place.
const KEPT_FOR: Duration = Duration::from_secs(60);

struct Hand {
    raised_at_ms: i64,
    seen: Instant,
}

#[derive(Default)]
struct Inner {
    hands: HashMap<(ChannelId, UserId), Hand>,
    /// So that two hands raised in one millisecond still have an order.
    latest_ms: i64,
}

#[derive(Clone, Default)]
pub struct RaisedHands {
    state: Arc<Mutex<Inner>>,
}

impl RaisedHands {
    /// When `user_id`'s hand counts as raised: when it went up if it is still known or `shown` in
    /// the room, else `now_ms`.
    pub fn raise(
        &self,
        channel_id: ChannelId,
        user_id: UserId,
        shown: Option<i64>,
        now_ms: i64,
    ) -> i64 {
        self.raise_at(channel_id, user_id, shown, (now_ms, Instant::now()))
    }

    fn raise_at(
        &self,
        channel_id: ChannelId,
        user_id: UserId,
        shown: Option<i64>,
        (now_ms, now): (i64, Instant),
    ) -> i64 {
        let mut state = self.lock();
        state
            .hands
            .retain(|_, hand| now.saturating_duration_since(hand.seen) <= KEPT_FOR);
        let known = state.hands.get(&(channel_id, user_id));
        let raised_at_ms = known
            .map(|hand| hand.raised_at_ms)
            .or(shown)
            .unwrap_or_else(|| now_ms.max(state.latest_ms + 1));
        state.latest_ms = state.latest_ms.max(raised_at_ms);
        state.hands.insert(
            (channel_id, user_id),
            Hand {
                raised_at_ms,
                seen: now,
            },
        );
        raised_at_ms
    }

    /// A sign that `user_id` is still in the call.
    pub fn seen(&self, channel_id: ChannelId, user_id: UserId) {
        self.seen_at(channel_id, user_id, Instant::now());
    }

    fn seen_at(&self, channel_id: ChannelId, user_id: UserId, now: Instant) {
        if let Some(hand) = self.lock().hands.get_mut(&(channel_id, user_id)) {
            hand.seen = now;
        }
    }

    /// Lowered, or left for good: the next raise goes to the end. Returns whether it was known as up.
    pub fn lower(&self, channel_id: ChannelId, user_id: UserId) -> bool {
        self.lock().hands.remove(&(channel_id, user_id)).is_some()
    }

    pub fn lower_all(&self, channel_id: ChannelId) {
        self.lock()
            .hands
            .retain(|(channel, _), _| *channel != channel_id);
    }

    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

#[cfg(test)]
mod tests {
    use uuid::Uuid;

    use super::*;

    fn people() -> (ChannelId, UserId, UserId) {
        (
            ChannelId(Uuid::now_v7()),
            UserId(Uuid::now_v7()),
            UserId(Uuid::now_v7()),
        )
    }

    #[test]
    fn a_second_raise_keeps_the_first_place() {
        let (hands, (call, ana, _)) = (RaisedHands::default(), people());
        assert_eq!(hands.raise(call, ana, None, 1_000), 1_000);
        assert_eq!(hands.raise(call, ana, None, 9_000), 1_000);
    }

    #[test]
    fn two_hands_in_one_millisecond_still_have_an_order() {
        let (hands, (call, ana, ben)) = (RaisedHands::default(), people());
        let first = hands.raise(call, ana, None, 1_000);
        assert!(hands.raise(call, ben, None, 1_000) > first);
    }

    #[test]
    fn a_dropped_connection_keeps_its_place_for_a_minute_after_the_last_beat() {
        let (hands, (call, ana, _)) = (RaisedHands::default(), people());
        let start = Instant::now();
        let after = |secs| start + Duration::from_secs(secs);
        hands.raise_at(call, ana, None, (1_000, start));
        hands.seen_at(call, ana, after(100));
        assert_eq!(
            hands.raise_at(call, ana, None, (159_000, after(159))),
            1_000
        );
        assert_eq!(
            hands.raise_at(call, ana, None, (300_000, after(300))),
            300_000
        );
    }

    #[test]
    fn a_lowered_hand_goes_to_the_end() {
        let (hands, (call, ana, ben)) = (RaisedHands::default(), people());
        hands.raise(call, ana, None, 1_000);
        hands.lower(call, ana);
        assert_eq!(hands.raise(call, ana, None, 2_000), 2_000);
        hands.raise(call, ben, None, 3_000);
        hands.lower_all(call);
        assert_eq!(hands.raise(call, ana, None, 4_000), 4_000);
    }

    #[test]
    fn after_a_restart_the_hand_the_room_shows_keeps_its_time() {
        let (hands, (call, ana, _)) = (RaisedHands::default(), people());
        assert_eq!(hands.raise(call, ana, Some(1_000), 9_000), 1_000);
    }
}
