// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How fast Discord takes webhook messages in one channel or thread, however many webhooks it
//! has: about thirty at once, and then one every two seconds (measured, not documented).
//!
//! Who runs into it gets a 429, and an address with too many of those is locked out. So the link
//! counts for itself.

use std::collections::HashMap;
use std::hash::Hash;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use slimm_discord::ids::Snowflake;

use crate::ids::{ChannelId, UserId};

struct Left {
    posts: f64,
    at: Instant,
}

pub(super) struct Pace<K = Snowflake> {
    a_minute: f64,
    left: Mutex<HashMap<K, Left>>,
}

impl<K: Eq + Hash> Pace<K> {
    pub fn new(a_minute: u32) -> Self {
        Self {
            a_minute: f64::from(a_minute.max(1)),
            left: Mutex::default(),
        }
    }

    fn left(&self) -> std::sync::MutexGuard<'_, HashMap<K, Left>> {
        self.left.lock().expect("nothing panics under this lock")
    }

    fn now(&self, left: &Left, now: Instant) -> f64 {
        let back = now.duration_since(left.at).as_secs_f64() * self.a_minute / 60.0;
        (left.posts + back).min(self.a_minute)
    }

    /// How long the next post has to wait.
    pub fn rest(&self, place: K, now: Instant) -> Duration {
        let left = self.left();
        let posts = left
            .get(&place)
            .map_or(self.a_minute, |left| self.now(left, now));
        Duration::from_secs_f64((1.0 - posts).max(0.0) * 60.0 / self.a_minute)
    }

    pub fn spend(&self, place: K, now: Instant) {
        let mut left = self.left();
        let posts = left
            .get(&place)
            .map_or(self.a_minute, |left| self.now(left, now));
        // A place that rested long enough is like one that never posted.
        left.retain(|_, left| self.now(left, now) < self.a_minute);
        let posts = (posts - 1.0).max(0.0);
        left.insert(place, Left { posts, at: now });
    }
}

/// Parts of answers that one member may have on their way to one place at once.
const OF_ONE_MEMBER: u32 = 10;

/// What one member may take of the pace of a place, so that others get through beside them.
pub(super) struct Shares(Pace<(UserId, ChannelId)>);

impl Default for Shares {
    fn default() -> Self {
        Self(Pace::new(OF_ONE_MEMBER))
    }
}

impl Shares {
    /// Counts an answer of so many parts, or says how long its author has to wait.
    pub fn take(
        &self,
        of: (UserId, ChannelId),
        parts: usize,
        now: Instant,
    ) -> Result<(), Duration> {
        let rest = self.0.rest(of, now);
        if !rest.is_zero() {
            return Err(rest);
        }
        for _ in 0..parts {
            self.0.spend(of, now);
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_member_leaves_room_for_the_others() {
        let (shares, began) = (Shares::default(), Instant::now());
        let [ann, bob] = [1, 2].map(|n| UserId(uuid::Uuid::from_u128(n)));
        let place = ChannelId(uuid::Uuid::from_u128(3));
        for _ in 0..5 {
            assert_eq!(shares.take((ann, place), 2, began), Ok(()));
        }
        let wait = Duration::from_secs(6);
        assert_eq!(shares.take((ann, place), 1, began), Err(wait));
        assert_eq!(shares.take((bob, place), 1, began), Ok(()));
        assert_eq!(shares.take((ann, place), 1, began + wait), Ok(()));
    }

    const HERE: Snowflake = Snowflake(1);

    #[test]
    fn thirty_go_at_once_and_then_one_every_two_seconds() {
        let (pace, began) = (Pace::new(30), Instant::now());
        for _ in 0..30 {
            assert_eq!(pace.rest(HERE, began), Duration::ZERO);
            pace.spend(HERE, began);
        }
        assert_eq!(pace.rest(HERE, began), Duration::from_secs(2));
        assert_eq!(pace.rest(Snowflake(2), began), Duration::ZERO);
        let later = began + Duration::from_secs(2);
        assert_eq!(pace.rest(HERE, later), Duration::ZERO);
        pace.spend(HERE, later);
        assert_eq!(pace.rest(HERE, later), Duration::from_secs(2));
    }

    #[test]
    fn a_place_that_rested_is_forgotten() {
        let (pace, began) = (Pace::new(30), Instant::now());
        pace.spend(HERE, began);
        pace.spend(Snowflake(2), began + Duration::from_secs(60));
        assert_eq!(pace.left().len(), 1);
    }
}
