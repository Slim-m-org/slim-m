// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The keys that sign proofs. The first one signs, every one is published.

use anyhow::{Context, ensure};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use ed25519_dalek::{Signer as _, SigningKey};
use rand_core::{OsRng, RngCore as _};
use serde_json::{Value, json};
use sha2::{Digest as _, Sha256};

struct Key {
    id: String,
    secret: SigningKey,
}

pub struct Keys(Vec<Key>);

fn public(secret: &SigningKey) -> String {
    URL_SAFE_NO_PAD.encode(secret.verifying_key().as_bytes())
}

/// The key's name: its RFC 7638 thumbprint, so nobody has to think of one.
fn id_of(secret: &SigningKey) -> String {
    let x = public(secret);
    let canonical = format!(r#"{{"crv":"Ed25519","kty":"OKP","x":"{x}"}}"#);
    URL_SAFE_NO_PAD.encode(Sha256::digest(canonical))
}

/// A new secret key, as `PORTAL_KEYS` takes it.
pub fn new_key() -> String {
    let mut seed = [0u8; 32];
    OsRng.fill_bytes(&mut seed);
    URL_SAFE_NO_PAD.encode(seed)
}

impl Keys {
    pub fn read(text: &str) -> anyhow::Result<Self> {
        let keys = text
            .split(',')
            .map(str::trim)
            .filter(|one| !one.is_empty())
            .map(|one| {
                let seed = URL_SAFE_NO_PAD.decode(one).ok();
                let seed: Option<[u8; 32]> = seed.and_then(|seed| seed.try_into().ok());
                let secret = SigningKey::from_bytes(&seed.context("PORTAL_KEYS has a wrong key")?);
                Ok(Key {
                    id: id_of(&secret),
                    secret,
                })
            })
            .collect::<anyhow::Result<Vec<_>>>()?;
        ensure!(!keys.is_empty(), "PORTAL_KEYS is empty");
        Ok(Self(keys))
    }

    /// `claims` as a signed token of its own type, so it can never pass for another kind.
    pub fn sign(&self, claims: &Value) -> String {
        let key = &self.0[0];
        let header = json!({ "alg": "EdDSA", "typ": "slimm-link+jwt", "kid": key.id });
        let part = |value: &Value| URL_SAFE_NO_PAD.encode(value.to_string());
        let signed = format!("{}.{}", part(&header), part(claims));
        let signature = key.secret.sign(signed.as_bytes()).to_bytes();
        format!("{signed}.{}", URL_SAFE_NO_PAD.encode(signature))
    }

    /// A second key for the visits under way, from the one that signs, so there is one less to keep.
    pub fn visit_key(&self) -> [u8; 32] {
        let mut key = [0u8; 32];
        hkdf::Hkdf::<Sha256>::new(None, self.0[0].secret.as_bytes())
            .expand(b"slimm-portal visit v1", &mut key)
            .expect("32 bytes are a valid length");
        key
    }

    /// The public halves, for `/.well-known/jwks.json`.
    pub fn published(&self) -> Value {
        let keys: Vec<Value> = self
            .0
            .iter()
            .map(|key| {
                json!({ "kty": "OKP", "crv": "Ed25519", "alg": "EdDSA", "use": "sig",
                    "kid": key.id, "x": public(&key.secret) })
            })
            .collect();
        json!({ "keys": keys })
    }
}

#[cfg(test)]
mod tests {
    use super::{Keys, new_key};

    #[test]
    fn the_first_key_signs_and_all_are_published() {
        let (old, new) = (new_key(), new_key());
        let keys = Keys::read(&format!("{old}, {new}")).unwrap();
        assert_eq!(keys.published()["keys"].as_array().unwrap().len(), 2);
        assert_ne!(keys.0[0].id, keys.0[1].id);
        let alone = Keys::read(&old).unwrap();
        assert_eq!(alone.0[0].id, keys.0[0].id);
        assert!(!keys.published().to_string().contains(&old));
    }

    #[test]
    fn a_wrong_key_stops_the_start() {
        for wrong in ["", " , ", "short", "not base64 at all!"] {
            assert!(Keys::read(wrong).is_err(), "{wrong}");
        }
    }
}
