// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Cards as an app would bring them to an encrypted call.

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use slimm_server::voice::{CARD_BYTES, CardBytes, SEALED_KEY_BYTES, card_id};

/// A person's card made on an installed app. `mark` stands for the app's own key.
pub fn card_bytes(call: &str, channel: &str, user: &str, mark: u8) -> CardBytes {
    let id = |raw: &str| *raw.parse::<uuid::Uuid>().expect("an id").as_bytes();
    let mut card = [0u8; CARD_BYTES];
    card[..3].fill(1);
    card[3..19].copy_from_slice(&id(call));
    card[19..35].copy_from_slice(&id(channel));
    card[35..51].copy_from_slice(&id(user));
    card[51..53].fill(1);
    card[54..].fill(mark);
    card
}

/// The card in base64 and its id in hex.
pub fn card(call: &str, channel: &str, user: &str, mark: u8) -> (String, String) {
    let bytes = card_bytes(call, channel, user, mark);
    let id = card_id(&bytes).iter().map(|b| format!("{b:02x}")).collect();
    (BASE64.encode(bytes), id)
}

/// Something of a sealed key's size.
pub fn sealed(mark: u8) -> String {
    BASE64.encode([mark; SEALED_KEY_BYTES])
}
