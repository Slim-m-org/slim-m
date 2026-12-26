// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One visit, carried by the browser itself: sealed, for ten minutes, and tied to a cookie.
//! So the portal keeps nothing, and a value from one browser is worth nothing in another.

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use chacha20poly1305::aead::{Aead as _, Payload};
use chacha20poly1305::{ChaCha20Poly1305, KeyInit as _, Nonce};
use rand_core::{OsRng, RngCore as _};
use serde::{Deserialize, Serialize};
use sha2::{Digest as _, Sha256};

pub const LIFETIME_SECONDS: u64 = 600;
const NONCE_BYTES: usize = 12;

/// How far the visit has come; a value of one step does not open at another.
#[derive(Clone, Copy)]
pub enum Step {
    Asked,
    AtDiscord,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Visit {
    pub space: String,
    pub state: String,
    pub challenge: String,
    until: u64,
    browser: String,
}

fn browser_of(cookie: &str) -> String {
    URL_SAFE_NO_PAD.encode(Sha256::digest(cookie))
}

fn random<const N: usize>() -> [u8; N] {
    let mut bytes = [0u8; N];
    OsRng.fill_bytes(&mut bytes);
    bytes
}

/// A fresh value for the cookie.
pub fn new_cookie() -> String {
    URL_SAFE_NO_PAD.encode(random::<32>())
}

impl Visit {
    pub fn new((space, state, challenge): (&str, &str, &str), cookie: &str, now: u64) -> Self {
        Self {
            space: space.to_owned(),
            state: state.to_owned(),
            challenge: challenge.to_owned(),
            until: now + LIFETIME_SECONDS,
            browser: browser_of(cookie),
        }
    }
}

pub struct Seal(ChaCha20Poly1305);

impl Seal {
    /// The key comes from the Discord secret, so that there is no second secret to look after.
    pub fn new(secret: &str) -> Self {
        let mut key = [0u8; 32];
        hkdf::Hkdf::<Sha256>::new(None, secret.as_bytes())
            .expand(b"slimm-portal visit v1", &mut key)
            .expect("32 bytes are a valid length");
        Self(ChaCha20Poly1305::new(&key.into()))
    }

    pub fn close(&self, step: Step, visit: &Visit) -> String {
        let nonce = random::<NONCE_BYTES>();
        let msg = &serde_json::to_vec(visit).expect("a visit is plain text");
        let aad = &[step as u8];
        let sealed = self
            .0
            .encrypt(Nonce::from_slice(&nonce), Payload { msg, aad })
            .expect("a visit is short");
        URL_SAFE_NO_PAD.encode([nonce.as_slice(), &sealed].concat())
    }

    /// The visit, if it is ours, of this step and browser, and still running.
    pub fn open(&self, step: Step, sealed: &str, cookie: &str, now: u64) -> Option<Visit> {
        let bytes = URL_SAFE_NO_PAD.decode(sealed).ok()?;
        let (nonce, msg) = bytes.split_at_checked(NONCE_BYTES)?;
        let aad = &[step as u8];
        let plain = self
            .0
            .decrypt(Nonce::from_slice(nonce), Payload { msg, aad })
            .ok()?;
        let visit: Visit = serde_json::from_slice(&plain).ok()?;
        (visit.until > now && visit.browser == browser_of(cookie)).then_some(visit)
    }
}

#[cfg(test)]
mod tests {
    use super::{LIFETIME_SECONDS, Seal, Step, Visit};

    #[test]
    fn a_visit_opens_only_in_its_browser_at_its_step_and_in_time() {
        let seal = Seal::new("a secret of the application");
        let visit = Visit::new(("https://chat.example", "state", "challenge"), "one", 100);
        let sealed = seal.close(Step::Asked, &visit);
        let open = |step, sealed: &str, cookie, now| seal.open(step, sealed, cookie, now);
        assert_eq!(open(Step::Asked, &sealed, "one", 100), Some(visit.clone()));
        assert_eq!(open(Step::Asked, &sealed, "two", 100), None);
        assert_eq!(open(Step::AtDiscord, &sealed, "one", 100), None);
        assert_eq!(
            open(Step::Asked, &sealed, "one", 100 + LIFETIME_SECONDS),
            None
        );
        let mut changed = sealed.clone().into_bytes();
        changed[30] = if changed[30] == b'A' { b'B' } else { b'A' };
        let changed = String::from_utf8(changed).unwrap();
        assert_eq!(open(Step::Asked, &changed, "one", 100), None);
        assert_eq!(open(Step::Asked, "", "one", 100), None);
        assert!(!sealed.contains("chat"));
        let other = Seal::new("a secret of somebody else");
        assert_eq!(other.open(Step::Asked, &sealed, "one", 100), None);
    }
}
