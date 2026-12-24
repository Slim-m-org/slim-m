// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A person's press, command or form as Discord's interaction, and the token a bot answers it with.

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use hmac::{Hmac, Mac};
use sha2::{Digest, Sha256};
use slimm_discord::ids::Snowflake;
use uuid::Uuid;

use super::extras::InteractionExtra;
use crate::ids::UserId;
use crate::store::{Interaction, InteractionKind, Store};

pub(crate) mod answer;
pub(crate) mod modal;
mod payload;
mod resolved;
mod submitted;
mod texts;

pub(crate) use payload::payload;

const TAG_BYTES: usize = 16;
/// Two ids and a time.
const SAID_BYTES: usize = 40;

/// What a token says of its interaction. Redeeming one holds all three against the record,
/// so it is good for nothing but the one interaction it was made for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Pass {
    pub(crate) wire_id: Uuid,
    pub(crate) bot: UserId,
    created_at: i64,
}

impl Pass {
    pub(crate) fn of(interaction: &Interaction) -> Self {
        Self {
            wire_id: interaction.wire_id,
            bot: interaction.bot_id,
            created_at: interaction.created_at,
        }
    }

    fn bytes(&self) -> Vec<u8> {
        let time = self.created_at.to_be_bytes();
        [
            self.wire_id.as_bytes().as_slice(),
            self.bot.0.as_bytes(),
            &time,
        ]
        .concat()
    }

    /// It needs no storage: the server recognises its own.
    pub(crate) fn token(&self, key: &[u8; 32]) -> String {
        let said = self.bytes();
        let tag = tag(key, &said);
        URL_SAFE_NO_PAD.encode([said.as_slice(), &tag].concat())
    }

    /// What a token of our own says; the caller still compares it with the record.
    pub(crate) fn read(key: &[u8; 32], token: &str) -> Option<Self> {
        let parts = URL_SAFE_NO_PAD.decode(token).ok()?;
        let (said, given) = parts.split_at_checked(SAID_BYTES)?;
        // Hashed first, so the time a comparison takes says nothing about the tag.
        if Sha256::digest(given) != Sha256::digest(tag(key, said)) {
            return None;
        }
        Some(Self {
            wire_id: Uuid::from_slice(&said[..16]).ok()?,
            bot: UserId(Uuid::from_slice(&said[16..32]).ok()?),
            created_at: i64::from_be_bytes(said[32..].try_into().ok()?),
        })
    }
}

fn tag(key: &[u8; 32], said: &[u8]) -> [u8; TAG_BYTES] {
    let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("any key length works");
    mac.update(b"interaction");
    mac.update(said);
    let whole = mac.finalize().into_bytes();
    std::array::from_fn(|at| whole[at])
}

/// Its number for a bot. The server chose the id, so the rule always fits.
pub(crate) fn number(wire_id: Uuid) -> Snowflake {
    Snowflake::from_uuid(wire_id).unwrap_or_default()
}

/// Discord's type for each kind; `None` for the native controls it has nothing like.
pub(crate) fn wire_kind(kind: InteractionKind) -> Option<u8> {
    use slimm_discord::interaction as wire;
    match kind {
        InteractionKind::Button | InteractionKind::Select => Some(wire::COMPONENT),
        InteractionKind::FormSubmit => Some(wire::MODAL_SUBMIT),
        InteractionKind::Command => Some(wire::COMMAND),
        InteractionKind::Autocomplete => Some(wire::AUTOCOMPLETE),
        InteractionKind::MessageMenu | InteractionKind::CallControl => None,
    }
}

/// What to remember on a message that answers `interaction`.
pub(crate) async fn cause(
    store: &Store,
    interaction: &Interaction,
) -> anyhow::Result<InteractionExtra> {
    let origin = match interaction.kind {
        InteractionKind::FormSubmit => store.origin_of_submission(interaction.id).await?,
        _ => None,
    };
    Ok(InteractionExtra {
        origin: origin.as_ref().map(remembered).map(Box::new),
        ..remembered(interaction)
    })
}

fn remembered(interaction: &Interaction) -> InteractionExtra {
    let name = match interaction.kind {
        InteractionKind::Command => interaction.custom_id.clone(),
        _ => String::new(),
    };
    InteractionExtra {
        id: interaction.wire_id,
        kind: wire_kind(interaction.kind).unwrap_or_default(),
        user: interaction.clicker_id.0,
        name,
        message: interaction.message_id.map(|id| id.0),
        origin: None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_token_of_our_own_is_read_and_it_says_whose_it_is() {
        let pass = |bot| Pass {
            wire_id: Uuid::from_u128(7),
            bot: UserId(Uuid::from_u128(bot)),
            created_at: 5,
        };
        let key = [3; 32];
        let made = pass(1).token(&key);
        assert_eq!(Pass::read(&key, &made), Some(pass(1)));
        assert_ne!(made, pass(2).token(&key));
        assert_eq!(Pass::read(&[4; 32], &made), None);
        assert_eq!(Pass::read(&key, &made[..made.len() - 2]), None);
        assert_eq!(Pass::read(&key, "not a token"), None);

        let mut parts = URL_SAFE_NO_PAD.decode(&made).unwrap();
        parts[16..32].copy_from_slice(Uuid::from_u128(2).as_bytes());
        assert_eq!(Pass::read(&key, &URL_SAFE_NO_PAD.encode(parts)), None);
    }
}
