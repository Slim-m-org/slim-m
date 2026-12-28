// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The payloads of [`super::Event::CallCard`] and [`super::Event::CallKeys`]: who is in an
//! encrypted call, and the sealed keys that go around in it.

use std::sync::Arc;

use uuid::Uuid;

use crate::ids::{ChannelId, UserId};
use crate::voice::{CardId, SealedKey, VouchedCard};

#[derive(Debug)]
pub struct CallCardNews {
    pub channel_id: ChannelId,
    pub call_id: Uuid,
    /// The people with a card in the call; nobody else is told.
    pub audience: Vec<UserId>,
    pub change: CardChange,
}

#[derive(Debug)]
pub enum CardChange {
    /// Somebody's app has a card now. `replaces` is their earlier one, whose app is out.
    Joined {
        card: Arc<VouchedCard>,
        replaces: Option<CardId>,
    },
    /// The server's word that somebody left, was removed or was given up.
    Left { user_id: UserId, card_id: CardId },
    /// Somebody wants in with an app that cannot encrypt, and was turned away.
    KeptOut { user_id: UserId },
}

#[derive(Debug)]
pub struct CallKeyNews {
    pub channel_id: ChannelId,
    pub call_id: Uuid,
    pub from_card: CardId,
    pub notice: KeyNotice,
}

#[derive(Debug)]
pub enum KeyNotice {
    /// A sender's newest key, sealed for each receiver. A connection passes on only its own.
    Sealed { number: u32, boxes: Vec<SealedFor> },
    /// The card's owner lacks the newest key of each of `asked`.
    Wanted { asked: Arc<[UserId]> },
}

#[derive(Debug)]
pub struct SealedFor {
    pub to: UserId,
    pub to_card: CardId,
    pub sealed: SealedKey,
}
