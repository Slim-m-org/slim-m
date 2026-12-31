// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who was on each call lately and what they were called, so a spoken name still finds someone who
//! left or renamed in the seconds before the server acted. Memory only, refreshed from the
//! webhook roster and never from the SFU, because the loop that fills it serves every call.

use std::collections::HashMap;

use crate::arrange::Arrange as _;
use crate::ids::{ChannelId, UserId};

/// A person not seen for this long is forgotten.
const FORGET_AFTER_MS: i64 = 30_000;
/// How long before a line began a person may have been last seen and still count.
const LOOK_BACK_MS: i64 = 6_000;

/// A person and the names they have had lately.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Seen {
    pub user_id: UserId,
    pub names: Vec<String>,
}

/// Per channel, per person, each name and when it was last seen.
#[derive(Debug, Default)]
pub struct RecentNames {
    channels: HashMap<ChannelId, HashMap<UserId, HashMap<String, i64>>>,
}

impl RecentNames {
    /// Notes `names` as `user` had them at `now`.
    pub fn note(&mut self, channel: ChannelId, user: UserId, names: &[String], now: i64) {
        let seen = self
            .channels
            .entry(channel)
            .or_default()
            .entry(user)
            .or_default();
        for name in names {
            seen.insert(name.clone(), now);
        }
    }

    /// Forgets names, people and channels not seen for 30 s.
    pub fn forget(&mut self, now: i64) {
        for people in self.channels.values_mut() {
            for names in people.values_mut() {
                names.retain(|_, at| now - *at < FORGET_AFTER_MS);
            }
            people.retain(|_, names| !names.is_empty());
        }
        self.channels.retain(|_, people| !people.is_empty());
    }

    /// Everyone and every name last seen on `channel` at or after 6 s before `line_start_ms`.
    pub fn near(&self, channel: ChannelId, line_start_ms: i64) -> Vec<Seen> {
        let cutoff = line_start_ms - LOOK_BACK_MS;
        let Some(people) = self.channels.get(&channel) else {
            return Vec::new();
        };
        let mut seen: Vec<Seen> = people
            .iter()
            .filter_map(|(user_id, names)| {
                let mut names: Vec<String> = names
                    .iter()
                    .filter(|(_, at)| **at >= cutoff)
                    .map(|(name, _)| name.clone())
                    .collect();
                names.arrange();
                (!names.is_empty()).then_some(Seen {
                    user_id: *user_id,
                    names,
                })
            })
            .collect();
        seen.arrange_by_key(|s| s.user_id.to_string());
        seen
    }
}

#[cfg(test)]
mod tests;
