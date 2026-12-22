// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A person's press, command or form as Discord's interaction, and the token a bot answers it with.

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use hmac::{Hmac, Mac};
use sha2::{Digest, Sha256};
use uuid::Uuid;

use super::extras::InteractionExtra;
use crate::ids::InteractionId;
use crate::store::{Interaction, InteractionKind, Store};

pub(crate) mod answer;
pub(crate) mod modal;
mod payload;
mod resolved;
mod texts;

pub(crate) use payload::payload;

const TAG_BYTES: usize = 16;

fn tag(key: &[u8; 32], id: InteractionId) -> [u8; TAG_BYTES] {
    let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("any key length works");
    mac.update(b"interaction");
    mac.update(id.0.as_bytes());
    let whole = mac.finalize().into_bytes();
    std::array::from_fn(|at| whole[at])
}

/// The token of an interaction. It needs no storage: the server recognises its own.
pub(crate) fn token(key: &[u8; 32], id: InteractionId) -> String {
    let parts = [id.0.as_bytes().as_slice(), &tag(key, id)].concat();
    URL_SAFE_NO_PAD.encode(parts)
}

/// The interaction a token was made for.
pub(crate) fn redeem(key: &[u8; 32], token: &str) -> Option<InteractionId> {
    let parts = URL_SAFE_NO_PAD.decode(token).ok()?;
    let (id, given) = parts.split_at_checked(16)?;
    let id = InteractionId(Uuid::from_slice(id).ok()?);
    // Hashed first, so the time a comparison takes says nothing about the tag.
    let same = Sha256::digest(given) == Sha256::digest(tag(key, id));
    same.then_some(id)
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
        id: interaction.id.0,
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
    fn only_a_token_of_our_own_names_an_interaction() {
        let (key, id) = ([3; 32], InteractionId(Uuid::now_v7()));
        let made = token(&key, id);
        assert_eq!(redeem(&key, &made), Some(id));
        assert_eq!(redeem(&[4; 32], &made), None);
        assert_eq!(redeem(&key, &made[..made.len() - 2]), None);
        assert_eq!(redeem(&key, "not a token"), None);
    }
}
