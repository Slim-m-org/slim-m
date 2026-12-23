// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which tokens were good a short while ago, so that a bot goes on working behind an address from
//! which somebody else tries bad ones. It opens nothing: every call signs in all the same.

use std::collections::HashMap;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use sha2::{Digest, Sha256};

/// Far more bots than one server has.
const MOST: usize = 1000;
const KEPT_FOR: Duration = Duration::from_secs(60 * 60);

type Hash = [u8; 32];

#[derive(Default)]
pub(super) struct KnownTokens(Mutex<HashMap<Hash, Instant>>);

fn hash(token: &str) -> Hash {
    Sha256::digest(token).into()
}

impl KnownTokens {
    fn all(&self) -> MutexGuard<'_, HashMap<Hash, Instant>> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub(super) fn has(&self, token: &str) -> bool {
        let seen = self.all().get(&hash(token)).copied();
        seen.is_some_and(|seen| seen.elapsed() < KEPT_FOR)
    }

    /// Notes how signing in with `token` went.
    pub(super) fn note(&self, token: &str, is_good: bool) {
        let hash = hash(token);
        let mut all = self.all();
        if !is_good {
            all.remove(&hash);
            return;
        }
        if all.len() >= MOST && !all.contains_key(&hash) {
            let oldest = all.iter().min_by_key(|(_, seen)| **seen);
            if let Some(oldest) = oldest.map(|(hash, _)| *hash) {
                all.remove(&oldest);
            }
        }
        all.insert(hash, Instant::now());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_token_is_known_until_it_fails_and_the_oldest_makes_room() {
        let known = KnownTokens::default();
        known.note("good", true);
        assert!(known.has("good"));
        known.note("good", false);
        assert!(!known.has("good"));
        for n in 0..=MOST {
            known.note(&n.to_string(), true);
        }
        assert_eq!(known.all().len(), MOST);
        assert!(!known.has("0") && known.has(&MOST.to_string()));
    }
}
