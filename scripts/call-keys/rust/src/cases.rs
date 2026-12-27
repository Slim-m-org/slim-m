// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The example call: Alice, Ben, a music bot and Cleo in a browser, and everything that must be refused.

use crypto_box::SecretKey;
use ed25519_dalek::SigningKey;
use serde_json::{Value, json};

use crate::protocol::*;

const CHANNEL: [u8; 16] = [0xc1; 16];
const SERVER_SEED: [u8; 32] = [0x51; 32];

struct Party {
    name: &'static str,
    subject: [u8; 16],
    role: u8,
    app: u8,
    secret: [u8; 32],
    device_seed: Option<[u8; 32]>,
}

const PARTIES: [Party; 4] = [
    Party {
        name: "alice",
        subject: [0xa1; 16],
        role: ROLE_PERSON,
        app: 1,
        secret: [0x11; 32],
        device_seed: Some([0x1d; 32]),
    },
    Party {
        name: "ben",
        subject: [0xb2; 16],
        role: ROLE_PERSON,
        app: 1,
        secret: [0x22; 32],
        device_seed: None,
    },
    Party {
        name: "music",
        subject: [0xb0; 16],
        role: ROLE_BOT,
        app: 3,
        secret: [0x33; 32],
        device_seed: None,
    },
    Party {
        name: "cleo",
        subject: [0xc3; 16],
        role: ROLE_PERSON,
        app: 2,
        secret: [0x44; 32],
        device_seed: None,
    },
];

impl Party {
    fn card(&self) -> Card {
        Card {
            channel: CHANNEL,
            subject: self.subject,
            role: self.role,
            app: self.app,
            abilities: 0,
            box_public: SecretKey::from(self.secret).public_key().to_bytes(),
            device_public: self.device_seed.map_or([0; 32], |seed| {
                SigningKey::from_bytes(&seed).verifying_key().to_bytes()
            }),
        }
    }

    fn device_signature(&self, card: &[u8]) -> [u8; 64] {
        self.device_seed
            .map_or([0; 64], |seed| sign(&seed, LABEL_DEVICE, card))
    }
}

fn party(name: &str) -> &'static Party {
    PARTIES
        .iter()
        .find(|p| p.name == name)
        .expect("a known party")
}

fn server_public(seed: &[u8; 32]) -> [u8; 32] {
    SigningKey::from_bytes(seed).verifying_key().to_bytes()
}

pub fn build(words: &[&str]) -> Value {
    let cards: Vec<Value> = PARTIES
        .iter()
        .map(|p| {
            let card = p.card().encode();
            json!({
                "name": p.name,
                "channel": hex::encode(CHANNEL),
                "subject": hex::encode(p.subject),
                "role": p.role,
                "app": p.app,
                "abilities": 0,
                "box_secret": hex::encode(p.secret),
                "device_seed": p.device_seed.map(hex::encode),
                "card": hex::encode(card),
                "card_id": hex::encode(card_id(&card)),
                "device_signature": hex::encode(p.device_signature(&card)),
                "vouch": hex::encode(sign(&SERVER_SEED, LABEL_VOUCH, &card)),
            })
        })
        .collect();
    let keys: Vec<Value> = [
        ("alice", "ben", 1, 0x71, 0x01),
        ("ben", "alice", 17, 0x72, 0x02),
        ("music", "alice", 1, 0x73, 0x03),
        ("alice", "cleo", 4_294_967_295, 0x74, 0x04),
    ]
    .map(|(from, to, number, key, nonce)| key_vector(from, to, number, [key; 32], [nonce; 24]))
    .to_vec();
    let codes: Vec<Value> = [vec!["alice", "ben"], vec!["alice", "ben", "cleo"]]
        .into_iter()
        .map(|names| {
            let ids: Vec<_> = names
                .iter()
                .map(|n| card_id(&party(n).card().encode()))
                .collect();
            let (digest, code) = call_code(&ids, words);
            json!({ "cards": names, "digest": hex::encode(digest), "words": code })
        })
        .collect();
    json!({
        "about": "Made by scripts/call-keys/rust; the rules are in docs/call-encryption.md. Test keys only.",
        "server_seed": hex::encode(SERVER_SEED),
        "server_public": hex::encode(server_public(&SERVER_SEED)),
        "cards": cards,
        "keys": keys,
        "codes": codes,
        "refused_cards": refused_cards(),
        "refused_keys": refused_keys(),
    })
}

fn key_vector(from: &str, to: &str, number: u32, key: [u8; 32], nonce: [u8; 24]) -> Value {
    let (sender, receiver) = (party(from), party(to));
    let (from_card, to_card) = (sender.card(), receiver.card());
    let plain = key_plain(
        &card_id(&from_card.encode()),
        &card_id(&to_card.encode()),
        number,
        &key,
    );
    let message = seal_key(&plain, &nonce, &to_card.box_public, &sender.secret);
    let context = KeyContext {
        from: from_card,
        to: to_card,
        to_secret: receiver.secret,
        last: None,
    };
    assert_eq!(open_key(&message, &context), Ok((number, key)));
    json!({
        "from": from, "to": to, "number": number, "key_index": number % KEY_RING,
        "secret": hex::encode(key),
        "media_key": hex::encode(derive(&key, INFO_MEDIA)),
        "caption_key": hex::encode(derive(&key, INFO_CAPTION)), "nonce": hex::encode(nonce),
        "plain": hex::encode(plain), "message": hex::encode(message),
    })
}

fn refused_cards() -> Vec<Value> {
    let alice = party("alice");
    let good = alice.card();
    let sealed = |name: &str, reason: &str, card: &[u8], seed: &[u8; 32], device: [u8; 64]| {
        refused_card(name, reason, card, device, sign(seed, LABEL_VOUCH, card))
    };
    let own = |card: &[u8]| alice.device_signature(card);
    let edited = |at: usize, value: u8| {
        let mut bytes = good.encode();
        bytes[at] = value;
        bytes
    };
    let bytes = good.encode();
    let mut other_channel = good.clone();
    other_channel.channel = [0xc2; 16];
    let other_channel = other_channel.encode();
    let mut stretched = sign(&SERVER_SEED, LABEL_VOUCH, &bytes);
    add_group_order(&mut stretched);
    let wrong_label = sign(&SERVER_SEED, LABEL_DEVICE, &bytes);

    let mut out = vec![
        sealed(
            "one byte short",
            "length",
            &bytes[..100],
            &SERVER_SEED,
            own(&bytes),
        ),
        sealed(
            "a later version",
            "version",
            &edited(0, 2),
            &SERVER_SEED,
            own(&edited(0, 2)),
        ),
        sealed(
            "a key message as a card",
            "kind",
            &edited(1, 2),
            &SERVER_SEED,
            own(&edited(1, 2)),
        ),
        sealed(
            "an unknown role",
            "role",
            &edited(34, 4),
            &SERVER_SEED,
            own(&edited(34, 4)),
        ),
        sealed(
            "a person from a server program",
            "app",
            &edited(35, 3),
            &SERVER_SEED,
            own(&edited(35, 3)),
        ),
        sealed(
            "a bot from an app",
            "app",
            &edited(34, 2),
            &SERVER_SEED,
            own(&edited(34, 2)),
        ),
        sealed(
            "a card of another channel",
            "channel",
            &other_channel,
            &SERVER_SEED,
            own(&other_channel),
        ),
        sealed(
            "another server's vouch",
            "vouch",
            &bytes,
            &[0x52; 32],
            own(&bytes),
        ),
        refused_card(
            "a vouch made for another purpose",
            "vouch",
            &bytes,
            own(&bytes),
            wrong_label,
        ),
        refused_card(
            "a vouch with the group order added",
            "vouch",
            &bytes,
            own(&bytes),
            stretched,
        ),
        sealed(
            "a missing device signature",
            "device signature",
            &bytes,
            &SERVER_SEED,
            [0; 64],
        ),
    ];
    let mut no_device = good.clone();
    no_device.device_public = [0; 32];
    let no_device = no_device.encode();
    out.push(sealed(
        "a signature without a device key",
        "device signature",
        &no_device,
        &SERVER_SEED,
        own(&no_device),
    ));
    let mut identity_point = good.clone();
    identity_point.device_public = [0; 32];
    identity_point.device_public[0] = 1;
    let mut forged = [0u8; 64];
    forged[0] = 1;
    out.push(sealed(
        "a device key that accepts any text",
        "device signature",
        &identity_point.encode(),
        &SERVER_SEED,
        forged,
    ));
    for (name, point) in weak_points() {
        let mut weak = good.clone();
        weak.box_public = point;
        let weak = weak.encode();
        out.push(sealed(name, "weak key", &weak, &SERVER_SEED, own(&weak)));
    }
    out
}

/// Public keys whose shared secret is zero for every partner.
fn weak_points() -> [(&'static str, [u8; 32]); 4] {
    let mut one = [0u8; 32];
    one[0] = 1;
    let order_eight = "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800";
    let mut prime = [0xffu8; 32];
    prime[0] = 0xed;
    prime[31] = 0x7f;
    [
        ("a box key of zero", [0; 32]),
        ("a box key of one", one),
        (
            "a box key of order eight",
            hex::decode(order_eight).unwrap().try_into().unwrap(),
        ),
        ("a box key equal to the prime", prime),
    ]
}

fn add_group_order(signature: &mut [u8; 64]) {
    let order =
        hex::decode("edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010").unwrap();
    let mut carry = 0u16;
    for (byte, add) in signature[32..].iter_mut().zip(order) {
        carry += u16::from(*byte) + u16::from(add);
        *byte = carry as u8;
        carry >>= 8;
    }
}

fn refused_card(name: &str, reason: &str, card: &[u8], device: [u8; 64], vouch: [u8; 64]) -> Value {
    json!({
        "name": name, "reason": reason, "card": hex::encode(card),
        "device_signature": hex::encode(device), "vouch": hex::encode(vouch),
    })
}

fn refused_keys() -> Vec<Value> {
    let (alice, ben, music) = (party("alice"), party("ben"), party("music"));
    let id = |p: &Party| card_id(&p.card().encode());
    let to_ben = ben.card().box_public;
    let make = |from: &[u8; 32], to: &[u8; 32], number: u32, secret: &[u8; 32]| {
        seal_key(
            &key_plain(from, to, number, &[0x75; 32]),
            &[5; 24],
            &to_ben,
            secret,
        )
    };
    let case = |name: &str, reason: &str, message: Vec<u8>, last: Option<(u32, u8)>| {
        json!({
            "name": name, "reason": reason, "from": "alice", "to": "ben",
            "message": hex::encode(message),
            "last_number": last.map(|l| l.0), "last_key": last.map(|l| hex::encode([l.1; 32])),
        })
    };
    let good = make(&id(alice), &id(ben), 3, &alice.secret);
    let mut damaged = good.clone();
    damaged[60] ^= 1;
    let edited = |at: usize, value: u8| {
        let mut plain = key_plain(&id(alice), &id(ben), 3, &[0x75; 32]);
        plain[at] = value;
        seal_key(&plain, &[5; 24], &to_ben, &alice.secret)
    };
    // The shared secret of a pair is the same both ways, so only the card ids inside tell the direction.
    let reflected = seal_key(
        &key_plain(&id(ben), &id(alice), 3, &[0x75; 32]),
        &[5; 24],
        &alice.card().box_public,
        &ben.secret,
    );
    vec![
        case("one byte short", "length", good[..141].to_vec(), None),
        case("a changed byte", "does not open", damaged, None),
        case(
            "sealed by the music bot",
            "does not open",
            make(&id(alice), &id(ben), 3, &music.secret),
            None,
        ),
        case(
            "ben's own message sent back to him",
            "sender",
            reflected,
            None,
        ),
        case(
            "names another sender",
            "sender",
            make(&id(music), &id(ben), 3, &alice.secret),
            None,
        ),
        case(
            "names another receiver",
            "receiver",
            make(&id(alice), &id(music), 3, &alice.secret),
            None,
        ),
        case("a later version", "version", edited(0, 2), None),
        case("another kind", "kind", edited(1, 1), None),
        case(
            "number zero",
            "number",
            make(&id(alice), &id(ben), 0, &alice.secret),
            None,
        ),
        case(
            "an older key again",
            "old key",
            good.clone(),
            Some((4, 0x76)),
        ),
        case(
            "a second key under one number",
            "changed key",
            good,
            Some((3, 0x76)),
        ),
    ]
}

fn bytes<const N: usize>(value: &Value) -> [u8; N] {
    hex::decode(value.as_str().unwrap())
        .unwrap()
        .try_into()
        .unwrap()
}

/// Runs every refusal of `made` through the checks and returns how many there were.
pub fn check_refusals(made: &Value) -> usize {
    let present = |case: &Value| {
        let card = hex::decode(case["card"].as_str().unwrap()).unwrap();
        check_card(&Presented {
            card: &card,
            device_signature: bytes(&case["device_signature"]),
            vouch: bytes(&case["vouch"]),
            pinned_server: bytes(&made["server_public"]),
            channel: CHANNEL,
        })
        .map(|_| ())
    };
    // A bit from a later version must not lock anybody out.
    let mut later = party("ben").card();
    later.abilities = 0x81;
    let bytes_later = later.encode();
    let accepted = check_card(&Presented {
        card: &bytes_later,
        device_signature: [0; 64],
        vouch: sign(&SERVER_SEED, LABEL_VOUCH, &bytes_later),
        pinned_server: server_public(&SERVER_SEED),
        channel: CHANNEL,
    });
    assert_eq!(accepted, Ok(later));
    for card in made["cards"].as_array().unwrap() {
        assert_eq!(present(card), Ok(()), "{}", card["name"]);
    }
    let cards = made["refused_cards"].as_array().unwrap();
    for case in cards {
        assert_eq!(
            present(case),
            Err(case["reason"].as_str().unwrap()),
            "{}",
            case["name"]
        );
    }
    let keys = made["refused_keys"].as_array().unwrap();
    for case in keys {
        let (from, to) = (
            party(case["from"].as_str().unwrap()),
            party(case["to"].as_str().unwrap()),
        );
        let last = case["last_number"]
            .as_u64()
            .map(|n| (n as u32, bytes(&case["last_key"])));
        let context = KeyContext {
            from: from.card(),
            to: to.card(),
            to_secret: to.secret,
            last,
        };
        let message = hex::decode(case["message"].as_str().unwrap()).unwrap();
        let reason = case["reason"].as_str().unwrap();
        assert_eq!(
            open_key(&message, &context),
            Err(reason),
            "{}",
            case["name"]
        );
    }
    cards.len() + keys.len()
}
