// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which tokens were good a short while ago, so that a bot goes on working behind an address from
//! which somebody else tries bad ones. It opens nothing: every call signs in all the same.

use std::collections::HashMap;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use sha2::{Digest, Sha256};

use super::sign_in::Said;

/// Far more bots than one server has.
const MOST: usize = 1000;
const KEPT_FOR: Duration = Duration::from_secs(60 * 60);

type Hash = [u8; 32];

#[derive(Default)]
pub(super) struct KnownTokens(Mutex<HashMap<Hash, Instant>>);

/// Of the bot a token names and its secret. The same number can be spelled in many ways, and each
/// would take a place of its own.
fn hash(token: &Said) -> Hash {
    let named = token.named.map(|bot| bot.to_string());
    let named = named.unwrap_or_default();
    Sha256::digest(format!("{named} {}", token.plain)).into()
}

impl KnownTokens {
    fn all(&self) -> MutexGuard<'_, HashMap<Hash, Instant>> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub(super) fn has(&self, token: &Said) -> bool {
        let seen = self.all().get(&hash(token)).copied();
        seen.is_some_and(|seen| seen.elapsed() < KEPT_FOR)
    }

    /// Notes how signing in with `token` went.
    pub(super) fn note(&self, token: &Said, is_good: bool) {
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
    use base64::Engine as _;
    use base64::engine::general_purpose::STANDARD_NO_PAD;

    use super::*;

    #[test]
    fn a_token_is_known_until_it_fails_and_the_oldest_makes_room() {
        let known = KnownTokens::default();
        let good = Said::from("good");
        known.note(&good, true);
        assert!(known.has(&good));
        known.note(&good, false);
        assert!(!known.has(&good));
        let number = |n: usize| Said::from(n.to_string().as_str());
        for n in 0..=MOST {
            known.note(&number(n), true);
        }
        assert_eq!(known.all().len(), MOST);
        assert!(!known.has(&number(0)) && known.has(&number(MOST)));
    }

    #[test]
    fn a_token_is_one_however_its_number_is_written() {
        let known = KnownTokens::default();
        let secret = "aB3-_xyzaB3-_xyzaB3-_xyzaB3-_xyzaB3-_xyz012";
        let spelled = |number: &str| {
            let number = STANDARD_NO_PAD.encode(number);
            let (middle, rest) = secret.split_at(6);
            Said::from(format!("{number}.{middle}.{rest}0").as_str())
        };
        for number in ["4200", "04200", "004200"] {
            known.note(&spelled(number), true);
        }
        assert_eq!(known.all().len(), 1);
        assert!(known.has(&spelled("0004200")));
        assert!(!known.has(&spelled("4201")), "another bot");
        let plain = Said::from(format!("{}{secret}", crate::store::BOT_TOKEN_PREFIX).as_str());
        known.note(&spelled("0"), true);
        assert!(!known.has(&plain), "no number is not the number 0");
    }
}
