// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A name for one push to one device, the same however often it is tried, so a relay that
//! accepted it before the server died can drop the repeat. It is keyed: the relay learns neither
//! the message nor the device from it.

use hmac::{Hmac, Mac};
use sha2::Sha256;

use super::envelope::SealedMessage;
use super::sealing::TokenSlot;
use crate::ids::MessageId;

/// Enough that two never meet, and short, since a request carries up to a hundred.
const BYTES: usize = 12;

pub(super) fn name_all(key: &[u8; 32], message: MessageId, pushes: &mut [SealedMessage]) {
    for push in pushes {
        push.send_id = Some(name(key, message, push));
    }
}

fn name(key: &[u8; 32], message: MessageId, push: &SealedMessage) -> String {
    let mut mac = <Hmac<Sha256>>::new_from_slice(key).expect("HMAC takes a key of any length");
    mac.update(message.0.as_bytes());
    mac.update(push.device_id.0.as_bytes());
    mac.update(match push.slot {
        TokenSlot::Push => b"push",
        TokenSlot::Voip => b"voip",
    });
    let full = mac.finalize().into_bytes();
    full[..BYTES].iter().map(|b| format!("{b:02x}")).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ids::{DeviceId, UserId};

    fn push(device_id: DeviceId) -> SealedMessage {
        SealedMessage {
            user_id: UserId::generate(),
            device_id,
            platform: "ios".to_owned(),
            token: "t".to_owned(),
            slot: TokenSlot::Push,
            kind: "message",
            payload: String::new(),
            ring_id: None,
            send_id: None,
        }
    }

    #[test]
    fn a_repeat_has_the_same_name_and_nothing_else_has() {
        let (message, device) = (MessageId::generate(), DeviceId::generate());
        let named = |key: u8, message, device| name(&[key; 32], message, &push(device));
        let first = named(1, message, device);
        assert_eq!(first.len(), 2 * BYTES);
        assert_eq!(first, named(1, message, device));
        assert_ne!(first, named(1, MessageId::generate(), device));
        assert_ne!(first, named(1, message, DeviceId::generate()));
        assert_ne!(first, named(2, message, device), "another server");
    }
}
