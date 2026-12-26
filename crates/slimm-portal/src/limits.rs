// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How often one address may ask, counted in memory for the running minute and then forgotten.

use std::collections::HashMap;
use std::net::IpAddr;
use std::sync::{Mutex, PoisonError};

/// Above this many callers in one minute nobody new gets in, so the memory stays bounded.
const MOST_CALLERS: usize = 100_000;

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub enum Kind {
    Start,
    Answer,
    Space,
}

impl Kind {
    const fn a_minute(self) -> u32 {
        match self {
            Self::Start => 10,
            Self::Answer => 30,
            Self::Space => 60,
        }
    }
}

#[derive(Default)]
struct Minute {
    number: u64,
    seen: HashMap<(Kind, String), u32>,
}

#[derive(Default)]
pub struct Limits(Mutex<Minute>);

/// One home counts as one caller: an IPv6 network of 64 bits belongs to one connection.
pub fn caller(ip: IpAddr) -> String {
    match ip.to_canonical() {
        IpAddr::V4(ip) => ip.to_string(),
        IpAddr::V6(ip) => format!("{:x?}", &ip.segments()[..4]),
    }
}

impl Limits {
    pub fn allows(&self, kind: Kind, who: &str, now: u64) -> bool {
        let mut minute = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        if minute.number != now / 60 {
            *minute = Minute {
                number: now / 60,
                ..Minute::default()
            };
        }
        let key = (kind, who.to_owned());
        if minute.seen.len() >= MOST_CALLERS && !minute.seen.contains_key(&key) {
            return false;
        }
        let count = minute.seen.entry(key).or_default();
        *count = count.saturating_add(1);
        *count <= kind.a_minute()
    }
}

#[cfg(test)]
mod tests {
    use super::{Kind, Limits, MOST_CALLERS, caller};

    #[test]
    fn each_caller_and_kind_has_its_own_count_and_a_new_minute_starts_over() {
        let limits = Limits::default();
        for _ in 0..10 {
            assert!(limits.allows(Kind::Start, "a", 60));
        }
        assert!(!limits.allows(Kind::Start, "a", 119));
        assert!(limits.allows(Kind::Start, "b", 119));
        assert!(limits.allows(Kind::Answer, "a", 119));
        assert!(limits.allows(Kind::Start, "a", 120));
    }

    #[test]
    fn the_memory_is_bounded() {
        let limits = Limits::default();
        for one in 0..MOST_CALLERS {
            assert!(limits.allows(Kind::Answer, &one.to_string(), 0));
        }
        assert!(!limits.allows(Kind::Answer, "one more", 0));
        assert!(limits.allows(Kind::Answer, "5", 0));
        assert!(limits.allows(Kind::Answer, "one more", 60));
    }

    #[test]
    fn one_ipv6_network_is_one_caller() {
        let of = |text: &str| caller(text.parse().unwrap());
        assert_eq!(of("2001:db8:1:2::1"), of("2001:db8:1:2:ffff::9"));
        assert_ne!(of("2001:db8:1:2::1"), of("2001:db8:1:3::1"));
        assert_eq!(of("::ffff:192.0.2.1"), of("192.0.2.1"));
    }
}
