// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The call card of docs/call-encryption.md, section 5.1, as far as the server reads one: it
//! checks that a card says the truth about who brings it, and vouches for it.

use curve25519_dalek::montgomery::MontgomeryPoint;
use sha2::{Digest, Sha256};
use uuid::Uuid;

use crate::ids::{ChannelId, UserId};

pub const CARD_BYTES: usize = 86;
pub const CARD_ID_BYTES: usize = 32;
/// A sealed key message as it travels: the nonce and the box.
pub const SEALED_KEY_BYTES: usize = 174;
/// The version of the formats this server knows.
pub const VERSION: u8 = 1;

/// What the server's signature over a card starts with, so it can never pass for another kind.
pub const VOUCH_CONTEXT: &[u8] = b"slim-m call card vouch v1\0";
const CARD_ID_LABEL: &[u8] = b"slim-m call card id v1\0";

const KIND_CARD: u8 = 1;
const ROLE_PERSON: u8 = 1;
const APP_INSTALLED: u8 = 1;
const APP_BROWSER: u8 = 2;

pub type CardId = [u8; CARD_ID_BYTES];
pub type CardBytes = [u8; CARD_BYTES];
pub type SealedKey = [u8; SEALED_KEY_BYTES];

/// Who a card has to be about for the server to take it.
#[derive(Debug, Clone, Copy)]
pub struct Expected {
    pub call: Uuid,
    pub channel: ChannelId,
    pub user: UserId,
}

/// Why a card is not taken; the text is for a developer, since an app of ours never causes one.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CardFault {
    Malformed(&'static str),
    /// It was made for a call that is not the one running here.
    OtherCall,
}

pub fn card_id(card: &CardBytes) -> CardId {
    Sha256::new()
        .chain_update(CARD_ID_LABEL)
        .chain_update(card)
        .finalize()
        .into()
}

/// Checks a person's card in the order of section 5.1. Bots and spoken text have none yet.
pub fn check(bytes: &[u8], expected: Expected) -> Result<CardBytes, CardFault> {
    let fault = |what| Err(CardFault::Malformed(what));
    let Ok(card) = CardBytes::try_from(bytes) else {
        return fault("a card is 86 bytes");
    };
    if card[0] != VERSION || card[1] != KIND_CARD || card[2] < VERSION {
        return fault("this is not a card of a version the server knows");
    }
    if card[51] != ROLE_PERSON || !matches!(card[52], APP_INSTALLED | APP_BROWSER) {
        return fault("only a person's app can have a card");
    }
    if card[3..19] != expected.call.as_bytes()[..] {
        return Err(CardFault::OtherCall);
    }
    if card[19..35] != expected.channel.0.as_bytes()[..] {
        return fault("the card is for another channel");
    }
    if card[35..51] != expected.user.0.as_bytes()[..] {
        return fault("the card is somebody else's");
    }
    let mut public = [0u8; 32];
    public.copy_from_slice(&card[54..]);
    if is_weak(public) {
        return fault("the card's key is not usable");
    }
    Ok(card)
}

/// One of the few points that give everybody the same shared secret.
fn is_weak(public: [u8; 32]) -> bool {
    MontgomeryPoint(public).mul_clamped([0x42; 32]).0 == [0u8; 32]
}

#[cfg(test)]
mod tests {
    use serde_json::Value;

    use super::*;

    const VECTORS: &str = include_str!("../../../../scripts/call-keys/vectors.json");

    fn unhex(value: &Value) -> Vec<u8> {
        let text = value.as_str().unwrap();
        (0..text.len())
            .step_by(2)
            .map(|at| u8::from_str_radix(&text[at..at + 2], 16).unwrap())
            .collect()
    }

    /// Who the card itself says it is about, so only what is wrong with the bytes is left to refuse.
    fn own_words(card: &[u8]) -> Expected {
        let id = |at: usize| Uuid::from_slice(&card[at..at + 16]).unwrap();
        Expected {
            call: id(3),
            channel: ChannelId(id(19)),
            user: UserId(id(35)),
        }
    }

    #[test]
    fn the_shared_vectors_give_the_same_ids_and_refusals() {
        let vectors: Value = serde_json::from_str(VECTORS).unwrap();
        let mut people = 0;
        for case in vectors["cards"].as_array().unwrap() {
            let card = unhex(&case["card"]);
            let id = card_id(&card.as_slice().try_into().unwrap());
            assert_eq!(id.to_vec(), unhex(&case["card_id"]));
            let is_person = card[51] == ROLE_PERSON;
            assert_eq!(check(&card, own_words(&card)).is_ok(), is_person);
            people += usize::from(is_person);
        }
        assert!(people >= 2);

        let mut refused = 0;
        for case in vectors["refused_cards"].as_array().unwrap() {
            let reason = case["reason"].as_str().unwrap();
            if matches!(reason, "call" | "channel" | "vouch") {
                continue;
            }
            let card = unhex(&case["card"]);
            let about = match card.len() {
                CARD_BYTES => own_words(&card),
                _ => own_words(&[0u8; CARD_BYTES]),
            };
            let said = check(&card, about);
            assert!(matches!(said, Err(CardFault::Malformed(_))), "{reason}");
            refused += 1;
        }
        assert!(refused >= 8, "only {refused} cases were tried");
    }

    #[test]
    fn a_card_about_somebody_or_something_else_is_refused() {
        let vectors: Value = serde_json::from_str(VECTORS).unwrap();
        let card = unhex(&vectors["cards"][0]["card"]);
        let truth = own_words(&card);
        assert!(check(&card, truth).is_ok());
        let other = Uuid::from_u128(7);
        let elsewhere = Expected {
            call: other,
            ..truth
        };
        assert_eq!(check(&card, elsewhere), Err(CardFault::OtherCall));
        for wrong in [
            Expected {
                channel: ChannelId(other),
                ..truth
            },
            Expected {
                user: UserId(other),
                ..truth
            },
        ] {
            assert!(matches!(check(&card, wrong), Err(CardFault::Malformed(_))));
        }
    }
}
