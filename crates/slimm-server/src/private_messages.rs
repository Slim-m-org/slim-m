// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Bots' private answers for as long as they can still be used, in memory only.
//!
//! Decision 0037 keeps such a message out of the database. Its buttons and its
//! edits still need to know what was sent and to whom, for the quarter of an
//! hour an interaction lives.

use std::collections::{BTreeMap, HashMap};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use crate::components::layout;
use crate::components::{ComponentRow, INTERACTION_WINDOW_MS};
use crate::ephemeral::EphemeralMessage;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::now_ms;

/// Above this many held messages, expired ones are dropped on the next send.
const SWEEP_ABOVE: usize = 256;
/// What one bot may have held, and all together. Past it the oldest stop working early.
const PER_BOT: Weight = Weight {
    messages: 1_000,
    bytes: 8 * 1024 * 1024,
};
const IN_ALL: Weight = Weight {
    messages: 10_000,
    bytes: 64 * 1024 * 1024,
};

#[derive(Debug, Clone, Copy, Default)]
struct Weight {
    messages: usize,
    bytes: usize,
}

impl Weight {
    fn exceeds(self, most: Weight) -> bool {
        self.messages > most.messages || self.bytes > most.bytes
    }
}

#[derive(Debug, Clone)]
pub struct Held {
    pub message: Arc<EphemeralMessage>,
    pub recipient_id: UserId,
    expires_at: i64,
    /// What the Discord-compatible API keeps beside it.
    pub extras: Option<String>,
    /// The size of `message` as it was sent.
    bytes: usize,
}

impl Held {
    fn weight(&self) -> usize {
        self.bytes + self.extras.as_ref().map_or(0, String::len)
    }
}

/// Every held message, oldest first, since the server makes the ids; and what they add up to.
#[derive(Default)]
struct Shelf {
    held: BTreeMap<MessageId, Held>,
    bots: HashMap<UserId, Weight>,
    all: Weight,
}

impl Shelf {
    fn put(&mut self, held: Held) {
        self.take(held.message.id);
        let bot = held.message.author_id;
        for sum in [self.bots.entry(bot).or_default(), &mut self.all] {
            sum.messages += 1;
            sum.bytes += held.weight();
        }
        self.held.insert(held.message.id, held);
        while self.bots.get(&bot).is_some_and(|sum| sum.exceeds(PER_BOT)) {
            let theirs = |held: &&Held| held.message.author_id == bot;
            let oldest = self.held.values().find(theirs).map(|held| held.message.id);
            let Some(oldest) = oldest else { break };
            self.take(oldest);
        }
        while self.all.exceeds(IN_ALL) {
            let Some(oldest) = self.held.keys().next().copied() else {
                break;
            };
            self.take(oldest);
        }
    }

    fn take(&mut self, id: MessageId) -> Option<Held> {
        let held = self.held.remove(&id)?;
        let bot = held.message.author_id;
        for sum in [self.bots.entry(bot).or_default(), &mut self.all] {
            sum.messages -= 1;
            sum.bytes -= held.weight();
        }
        if self.bots.get(&bot).is_some_and(|sum| sum.messages == 0) {
            self.bots.remove(&bot);
        }
        Some(held)
    }

    /// An edit keeps a message under its old id, so an expired one may follow a live one.
    fn sweep(&mut self, now: i64) {
        let expired = self.held.values().filter(|held| held.expires_at <= now);
        let expired: Vec<_> = expired.map(|held| held.message.id).collect();
        for id in expired {
            self.take(id);
        }
    }
}

#[derive(Clone, Default)]
pub struct PrivateMessages(Arc<Mutex<Shelf>>);

impl PrivateMessages {
    fn shelf(&self) -> MutexGuard<'_, Shelf> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Keeps a new message, or the new form of one already held.
    pub fn hold(&self, recipient_id: UserId, message: Arc<EphemeralMessage>) {
        let now = now_ms();
        let bytes = message.size();
        let mut shelf = self.shelf();
        if shelf.all.messages > SWEEP_ABOVE {
            shelf.sweep(now);
        }
        let extras = shelf.take(message.id).and_then(|before| before.extras);
        shelf.put(Held {
            recipient_id,
            expires_at: now + INTERACTION_WINDOW_MS,
            extras,
            bytes,
            message,
        });
    }

    pub fn get(&self, id: MessageId) -> Option<Held> {
        let held = self.shelf().held.get(&id).cloned();
        held.filter(|held| held.expires_at > now_ms())
    }

    /// The messages of one bot that can still be used.
    pub fn of(&self, bot: UserId) -> Vec<MessageId> {
        let (shelf, now) = (self.shelf(), now_ms());
        let theirs = |held: &&Held| held.message.author_id == bot && held.expires_at > now;
        let theirs = shelf.held.values().filter(theirs);
        theirs.map(|held| held.message.id).collect()
    }

    pub fn set_extras(&self, id: MessageId, extras: Option<String>) {
        let mut shelf = self.shelf();
        if let Some(held) = shelf.take(id) {
            shelf.put(Held { extras, ..held });
        }
    }

    pub fn forget(&self, id: MessageId) {
        self.shelf().take(id);
    }

    /// The controls on `id` in `channel`, for the one person who sees them.
    pub fn controls_for(
        &self,
        (channel, id): (ChannelId, MessageId),
        person: UserId,
    ) -> Option<(UserId, Vec<ComponentRow>)> {
        let held = self.get(id).filter(|held| held.recipient_id == person)?;
        let message = held.message;
        let controls = match &message.layout {
            Some(layout) => layout::controls(&layout.pieces),
            None => message.components.clone(),
        };
        (message.channel_id == channel).then_some((message.author_id, controls))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use uuid::Uuid;

    fn message(bot: u128, text: usize) -> Arc<EphemeralMessage> {
        Arc::new(EphemeralMessage {
            id: MessageId(Uuid::now_v7()),
            channel_id: ChannelId(Uuid::nil()),
            author_id: UserId(Uuid::from_u128(bot)),
            author_display_name: String::new(),
            content: "x".repeat(text),
            in_reply_to_id: MessageId(Uuid::nil()),
            created_at: 0,
            attachments: Vec::new(),
            embeds: Vec::new(),
            components: Vec::new(),
            layout: None,
        })
    }

    #[test]
    fn a_bot_that_sends_without_end_pushes_out_its_own_oldest_only() {
        let held = PrivateMessages::default();
        let person = UserId(Uuid::from_u128(9));
        let (other, first) = (message(1, 1), message(2, 1));
        held.hold(person, other.clone());
        held.hold(person, first.clone());
        for _ in 0..PER_BOT.messages {
            held.hold(person, message(2, 1));
        }
        assert!(held.get(first.id).is_none() && held.get(other.id).is_some());
        assert_eq!(held.of(UserId(Uuid::from_u128(2))).len(), PER_BOT.messages);
    }

    #[test]
    fn long_texts_and_what_is_kept_beside_them_count_too() {
        let held = PrivateMessages::default();
        let person = UserId(Uuid::from_u128(9));
        let first = message(2, PER_BOT.bytes / 2);
        held.hold(person, first.clone());
        let second = message(2, 1);
        held.hold(person, second.clone());
        held.set_extras(second.id, Some("x".repeat(PER_BOT.bytes / 2)));
        assert!(held.get(first.id).is_none() && held.get(second.id).is_some());
        held.forget(second.id);
        let shelf = held.shelf();
        assert_eq!(
            (shelf.all.messages, shelf.all.bytes, shelf.bots.len()),
            (0, 0, 0)
        );
    }
}
