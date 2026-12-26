// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How often one caller may ask, counted in memory for the running minute and then forgotten.

use std::collections::HashMap;
use std::collections::hash_map::RandomState;
use std::hash::BuildHasher as _;
use std::net::IpAddr;
use std::sync::{Mutex, PoisonError};

/// How many callers one count holds, so the memory stays bounded.
const MOST_CALLERS: usize = 100_000;

/// One home is one caller: an IPv6 network of 64 bits belongs to one connection. The wider
/// network of 48 bits is counted as well, since one customer can hold every connection in it.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Caller {
    V4(u32),
    V6 { wide: u64, home: u64 },
    Unknown,
}

impl From<IpAddr> for Caller {
    fn from(ip: IpAddr) -> Self {
        match ip.to_canonical() {
            IpAddr::V4(ip) => Self::V4(ip.to_bits()),
            IpAddr::V6(ip) => {
                let home = (ip.to_bits() >> 64) as u64;
                Self::V6 {
                    wide: home >> 16,
                    home,
                }
            }
        }
    }
}

/// The calls of one minute. Only a hash of each caller is held, under a key that goes with it.
#[derive(Default)]
struct Count {
    minute: u64,
    key: RandomState,
    seen: HashMap<u64, u32>,
}

impl Count {
    fn turn_to(&mut self, minute: u64) {
        if self.minute != minute {
            *self = Self {
                minute,
                ..Self::default()
            };
        }
    }

    fn of(&self, who: u64) -> u32 {
        let seen = self.seen.get(&self.key.hash_one(who));
        seen.copied().unwrap_or_default()
    }

    /// When it is full it starts over: counting anew is better than turning everybody new away.
    fn add(&mut self, who: u64) {
        let who = self.key.hash_one(who);
        if self.seen.len() >= MOST_CALLERS && !self.seen.contains_key(&who) {
            self.seen.clear();
        }
        *self.seen.entry(who).or_default() += 1;
    }
}

/// One kind of call, counted apart from every other.
struct Kind {
    a_minute: u32,
    a_minute_wide: u32,
    counts: Mutex<Counts>,
}

#[derive(Default)]
struct Counts {
    v4: Count,
    homes: Count,
    wide: Count,
}

impl Counts {
    fn turn_to(&mut self, minute: u64) {
        for count in [&mut self.v4, &mut self.homes, &mut self.wide] {
            count.turn_to(minute);
        }
    }
}

impl Kind {
    fn new(a_minute: u32, a_minute_wide: u32) -> Self {
        Self {
            a_minute,
            a_minute_wide,
            counts: Mutex::default(),
        }
    }

    fn turned_to(&self, now: u64) -> std::sync::MutexGuard<'_, Counts> {
        let mut counts = self.counts.lock().unwrap_or_else(PoisonError::into_inner);
        counts.turn_to(now / 60);
        counts
    }

    /// Counts only what it allows, so a refused call takes nothing from its neighbours.
    fn allows(&self, who: Caller, now: u64) -> bool {
        let mut counts = self.turned_to(now);
        let Counts { v4, homes, wide } = &mut *counts;
        let mut asked = match who {
            Caller::V4(ip) => vec![(v4, ip.into(), self.a_minute)],
            Caller::V6 { wide: net, home } => vec![
                (homes, home, self.a_minute),
                (wide, net, self.a_minute_wide),
            ],
            // Out of the way of every address, which has 32 bits here.
            Caller::Unknown => vec![(v4, u64::MAX, self.a_minute)],
        };
        let is_allowed = asked
            .iter()
            .all(|(count, who, most)| count.of(*who) < *most);
        if is_allowed {
            for (count, who, _) in &mut asked {
                count.add(*who);
            }
        }
        is_allowed
    }
}

pub struct Limits {
    starts: Kind,
    answers: Kind,
}

impl Default for Limits {
    fn default() -> Self {
        Self {
            starts: Kind::new(10, 60),
            answers: Kind::new(30, 180),
        }
    }
}

impl Limits {
    pub fn allows_start(&self, who: Caller, now: u64) -> bool {
        self.starts.allows(who, now)
    }

    pub fn allows_answer(&self, who: Caller, now: u64) -> bool {
        self.answers.allows(who, now)
    }

    /// Drops the counts of a minute that is over, also when nobody asks any more.
    pub fn forget(&self, now: u64) {
        for kind in [&self.starts, &self.answers] {
            drop(kind.turned_to(now));
        }
    }

    #[cfg(test)]
    fn held(&self) -> usize {
        let held = |kind: &Kind| {
            let counts = kind.counts.lock().unwrap();
            counts.v4.seen.len() + counts.homes.seen.len() + counts.wide.seen.len()
        };
        held(&self.starts) + held(&self.answers)
    }
}

#[cfg(test)]
mod tests {
    use super::{Caller, Limits, MOST_CALLERS};

    fn of(text: &str) -> Caller {
        Caller::from(text.parse::<std::net::IpAddr>().unwrap())
    }

    #[test]
    fn each_caller_and_kind_has_its_own_count_and_a_new_minute_starts_over() {
        let limits = Limits::default();
        let (a, b) = (of("192.0.2.1"), of("192.0.2.2"));
        for _ in 0..10 {
            assert!(limits.allows_start(a, 60));
        }
        assert!(!limits.allows_start(a, 119));
        assert!(limits.allows_start(b, 119));
        assert!(limits.allows_start(Caller::Unknown, 119));
        assert!(limits.allows_answer(a, 119));
        assert!(limits.allows_start(a, 120));
    }

    #[test]
    fn a_wide_network_has_a_limit_of_its_own_and_takes_no_room() {
        let limits = Limits::default();
        let allowed = (0..=u16::MAX)
            .filter(|net| limits.allows_start(of(&format!("2001:db8:1:{net:x}::1")), 0))
            .count();
        assert_eq!(allowed, 60);
        assert_eq!(limits.held(), 61);
        assert!(limits.allows_start(of("2001:db8:2::1"), 0));
        assert!(limits.allows_start(of("192.0.2.1"), 0));
    }

    #[test]
    fn a_refused_home_takes_nothing_from_its_neighbours() {
        let limits = Limits::default();
        for _ in 0..1_000 {
            limits.allows_start(of("2001:db8:1:1::1"), 0);
        }
        assert!(limits.allows_start(of("2001:db8:1:2::1"), 0));
    }

    #[test]
    fn a_full_count_stays_bounded_and_lets_new_callers_in() {
        let limits = Limits::default();
        for ip in 0..=MOST_CALLERS as u32 + 5 {
            assert!(limits.allows_answer(Caller::V4(ip), 0));
            assert!(limits.held() <= MOST_CALLERS);
        }
        for _ in 0..30 {
            assert!(limits.allows_answer(of("198.51.100.9"), 0));
        }
        assert!(!limits.allows_answer(of("198.51.100.9"), 0));
    }

    #[test]
    fn nothing_is_held_once_the_minute_is_over() {
        let limits = Limits::default();
        limits.allows_start(of("192.0.2.1"), 0);
        limits.allows_answer(of("2001:db8::1"), 0);
        limits.forget(59);
        assert_eq!(limits.held(), 3);
        limits.forget(60);
        assert_eq!(limits.held(), 0);
    }

    #[test]
    fn one_ipv6_network_is_one_caller() {
        assert_eq!(of("2001:db8:1:2::1"), of("2001:db8:1:2:ffff::9"));
        assert_ne!(of("2001:db8:1:2::1"), of("2001:db8:1:3::1"));
        assert_eq!(of("::ffff:192.0.2.1"), of("192.0.2.1"));
    }
}
