// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The bytes of docs/call-encryption.md, section 5, written for clarity and for checking only.

use argon2::{Algorithm, Argon2, Params, Version};
use crypto_box::aead::Aead;
use crypto_box::{PublicKey, SalsaBox, SecretKey};
use curve25519_dalek::montgomery::MontgomeryPoint;
use ed25519_dalek::{Signature, Signer, SigningKey, VerifyingKey};
use hkdf::Hkdf;
use sha2::{Digest, Sha256};

pub const LABEL_CARD_ID: &[u8] = b"slim-m call card id v1\0";
pub const LABEL_VOUCH: &[u8] = b"slim-m call card vouch v1\0";
pub const LABEL_LIST: &[u8] = b"slim-m call list v1\0";
pub const LABEL_CODE: &[u8] = b"slim-m call code v1\0";
pub const LABEL_CODE_SALT: &[u8] = b"slim-m call code salt v1\0";

pub const INFO_MEDIA: &str = "slim-m call media v1";
/// Set aside for captions made on the speaker's own device; nothing uses it yet.
pub const INFO_CAPTION: &str = "slim-m call caption v1";

pub const VERSION: u8 = 1;
pub const KIND_CARD: u8 = 1;
pub const KIND_KEY: u8 = 2;
pub const CARD_BYTES: usize = 86;
pub const KEY_PLAIN_BYTES: usize = 134;
pub const KEY_BOX_BYTES: usize = 24 + 16 + KEY_PLAIN_BYTES;
pub const KEY_RING: u32 = 16;
pub const CODE_WORDS: usize = 5;
/// Every try of somebody who looks for two calls with the same words costs this much.
const CODE_PASSES: u32 = 16;

pub const ROLE_PERSON: u8 = 1;
pub const ROLE_BOT: u8 = 2;
pub const ROLE_SPEECH: u8 = 3;

pub type Refusal = &'static str;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Card {
    /// The highest version this app can do; the version in use is the first byte.
    pub highest: u8,
    pub call: [u8; 16],
    pub channel: [u8; 16],
    pub subject: [u8; 16],
    pub role: u8,
    pub app: u8,
    /// Bits for later; an unknown one is ignored, never refused.
    pub abilities: u8,
    pub box_public: [u8; 32],
}

impl Card {
    pub fn encode(&self) -> [u8; CARD_BYTES] {
        let mut out = [0u8; CARD_BYTES];
        out[0] = VERSION;
        out[1] = KIND_CARD;
        out[2] = self.highest;
        out[3..19].copy_from_slice(&self.call);
        out[19..35].copy_from_slice(&self.channel);
        out[35..51].copy_from_slice(&self.subject);
        out[51] = self.role;
        out[52] = self.app;
        out[53] = self.abilities;
        out[54..].copy_from_slice(&self.box_public);
        out
    }
}

pub fn hash(label: &[u8], body: &[u8]) -> [u8; 32] {
    Sha256::new()
        .chain_update(label)
        .chain_update(body)
        .finalize()
        .into()
}

pub fn card_id(card: &[u8]) -> [u8; 32] {
    hash(LABEL_CARD_ID, card)
}

pub fn sign(seed: &[u8; 32], label: &[u8], card: &[u8]) -> [u8; 64] {
    SigningKey::from_bytes(seed)
        .sign(&[label, card].concat())
        .to_bytes()
}

fn verified(public: &[u8; 32], label: &[u8], card: &[u8], signature: &[u8; 64]) -> bool {
    VerifyingKey::from_bytes(public).is_ok_and(|key| {
        let signature = Signature::from_bytes(signature);
        key.verify_strict(&[label, card].concat(), &signature)
            .is_ok()
    })
}

/// crypto_box accepts a public key of small order in silence; the shared secret is then all zero.
fn weak_box_key(public: &[u8; 32]) -> bool {
    MontgomeryPoint(*public).mul_clamped([0x42; 32]).0 == [0u8; 32]
}

fn part<const N: usize>(bytes: &[u8], at: usize) -> [u8; N] {
    bytes[at..at + N]
        .try_into()
        .expect("the length was checked")
}

/// What a card arrives with, and what the receiving app already knows.
pub struct Presented<'a> {
    pub card: &'a [u8],
    pub vouch: [u8; 64],
    pub pinned_server: [u8; 32],
    pub call: [u8; 16],
    pub channel: [u8; 16],
}

pub fn check_card(given: &Presented) -> Result<Card, Refusal> {
    let bytes = given.card;
    if bytes.len() != CARD_BYTES {
        return Err("length");
    }
    if bytes[0] != VERSION {
        return Err("version");
    }
    if bytes[1] != KIND_CARD {
        return Err("kind");
    }
    if bytes[2] < VERSION {
        return Err("highest version");
    }
    let card = Card {
        highest: bytes[2],
        call: part(bytes, 3),
        channel: part(bytes, 19),
        subject: part(bytes, 35),
        role: bytes[51],
        app: bytes[52],
        abilities: bytes[53],
        box_public: part(bytes, 54),
    };
    let app_fits = match card.role {
        ROLE_PERSON => matches!(card.app, 1 | 2),
        ROLE_BOT | ROLE_SPEECH => card.app == 3,
        _ => return Err("role"),
    };
    if !app_fits {
        return Err("app");
    }
    if card.call != given.call {
        return Err("call");
    }
    if card.channel != given.channel {
        return Err("channel");
    }
    if weak_box_key(&card.box_public) {
        return Err("weak key");
    }
    if !verified(&given.pinned_server, LABEL_VOUCH, bytes, &given.vouch) {
        return Err("vouch");
    }
    Ok(card)
}

pub fn key_plain(
    from: &[u8; 32],
    to: &[u8; 32],
    number: u32,
    key: &[u8; 32],
    list: &[u8; 32],
) -> Vec<u8> {
    [
        &[VERSION, KIND_KEY][..],
        from,
        to,
        &number.to_be_bytes(),
        key,
        list,
    ]
    .concat()
}

pub fn seal_key(plain: &[u8], nonce: &[u8; 24], to: &[u8; 32], from_secret: &[u8; 32]) -> Vec<u8> {
    let shared = SalsaBox::new(&PublicKey::from(*to), &SecretKey::from(*from_secret));
    let sealed = shared
        .encrypt(nonce.into(), plain)
        .expect("sealing a short message");
    [&nonce[..], &sealed].concat()
}

/// Both ends of one key message as the receiver knows them, and the last key taken from this sender.
pub struct KeyContext {
    pub from: Card,
    pub to: Card,
    pub to_secret: [u8; 32],
    pub last: Option<(u32, [u8; 32])>,
}

#[derive(Debug, PartialEq, Eq)]
pub enum Opened {
    New {
        number: u32,
        secret: [u8; 32],
        list: [u8; 32],
    },
    /// The same number and secret again: nothing is installed a second time, only the list counts.
    Repeat { list: [u8; 32] },
}

pub fn open_key(message: &[u8], context: &KeyContext) -> Result<Opened, Refusal> {
    if message.len() != KEY_BOX_BYTES {
        return Err("length");
    }
    let shared = SalsaBox::new(
        &PublicKey::from(context.from.box_public),
        &SecretKey::from(context.to_secret),
    );
    let plain = shared
        .decrypt((&message[..24]).into(), &message[24..])
        .map_err(|_| "does not open")?;
    if plain[0] != VERSION {
        return Err("version");
    }
    if plain[1] != KIND_KEY {
        return Err("kind");
    }
    if part::<32>(&plain, 2) != card_id(&context.from.encode()) {
        return Err("sender");
    }
    if part::<32>(&plain, 34) != card_id(&context.to.encode()) {
        return Err("receiver");
    }
    let number = u32::from_be_bytes(part(&plain, 66));
    let secret: [u8; 32] = part(&plain, 70);
    let list: [u8; 32] = part(&plain, 102);
    if number == 0 {
        return Err("number");
    }
    match context.last {
        Some((last, _)) if number < last => Err("old key"),
        Some((last, known)) if number == last && secret != known => Err("changed key"),
        Some((last, _)) if number == last => Ok(Opened::Repeat { list }),
        _ => Ok(Opened::New {
            number,
            secret,
            list,
        }),
    }
}

/// One key per use, sender and key number (HKDF-Expand, SHA-256). The info is plain ASCII.
pub fn derive(secret: &[u8; 32], label: &str, sender: &[u8; 32], number: u32) -> [u8; 32] {
    let info = format!("{label} {} {number:08x}", hex::encode(sender));
    let mut out = [0u8; 32];
    Hkdf::<Sha256>::from_prk(secret)
        .and_then(|h| {
            h.expand(info.as_bytes(), &mut out)
                .map_err(|_| hkdf::InvalidPrkLength)
        })
        .expect("fixed lengths");
    out
}

/// Everybody a sender knows of in the call, themselves included, in any order.
pub fn list_hash(card_ids: &[[u8; 32]]) -> [u8; 32] {
    hash(LABEL_LIST, &counted_and_sorted(card_ids))
}

fn counted_and_sorted(card_ids: &[[u8; 32]]) -> Vec<u8> {
    let mut sorted = card_ids.to_vec();
    sorted.sort_unstable();
    let count = u16::try_from(sorted.len()).expect("a call has fewer cards");
    [&count.to_be_bytes()[..], &sorted.concat()].concat()
}

/// The words everybody in the call can read to each other, over the cards of the people in it.
pub fn call_code(card_ids: &[[u8; 32]], words: &[&str]) -> ([u8; 32], Vec<String>) {
    let digest = hash(LABEL_CODE, &counted_and_sorted(card_ids));
    let salt = hash(LABEL_CODE_SALT, b"");
    let params = Params::new(64 * 1024, CODE_PASSES, 1, Some(16)).expect("fixed parameters");
    let mut out = [0u8; 16];
    Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
        .hash_password_into(&digest, &salt[..16], &mut out)
        .expect("fixed parameters");
    let bits = u128::from_be_bytes(out);
    let code = (0..CODE_WORDS)
        .map(|i| words[((bits >> (128 - 11 * (i + 1))) & 0x7ff) as usize].to_owned())
        .collect();
    (digest, code)
}
