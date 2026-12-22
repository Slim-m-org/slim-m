// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Bots' private answers for as long as they can still be used, in memory only.
//!
//! Decision 0037 keeps such a message out of the database. Its buttons and its
//! edits still need to know what was sent and to whom, for the quarter of an
//! hour an interaction lives.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use crate::components::{ComponentRow, INTERACTION_WINDOW_MS};
use crate::ephemeral::EphemeralMessage;
use crate::ids::{MessageId, UserId};
use crate::store::now_ms;

/// Above this many held messages, expired ones are dropped on the next send.
const SWEEP_ABOVE: usize = 256;

#[derive(Debug, Clone)]
pub struct Held {
    pub message: Arc<EphemeralMessage>,
    pub recipient_id: UserId,
    expires_at: i64,
    /// What the Discord-compatible API keeps beside it.
    pub extras: Option<String>,
}

#[derive(Clone, Default)]
pub struct PrivateMessages(Arc<Mutex<HashMap<MessageId, Held>>>);

impl PrivateMessages {
    fn all(&self) -> MutexGuard<'_, HashMap<MessageId, Held>> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Keeps a new message, or the new form of one already held.
    pub fn hold(&self, recipient_id: UserId, message: Arc<EphemeralMessage>) {
        let now = now_ms();
        let mut all = self.all();
        if all.len() > SWEEP_ABOVE {
            all.retain(|_, held| held.expires_at > now);
        }
        let extras = all.remove(&message.id).and_then(|before| before.extras);
        let held = Held {
            recipient_id,
            expires_at: now + INTERACTION_WINDOW_MS,
            extras,
            message,
        };
        all.insert(held.message.id, held);
    }

    pub fn get(&self, id: MessageId) -> Option<Held> {
        let held = self.all().get(&id).cloned();
        held.filter(|held| held.expires_at > now_ms())
    }

    /// The messages of one bot that can still be used.
    pub fn of(&self, bot: UserId) -> Vec<MessageId> {
        let (all, now) = (self.all(), now_ms());
        let theirs = |held: &&Held| held.message.author_id == bot && held.expires_at > now;
        all.values()
            .filter(theirs)
            .map(|held| held.message.id)
            .collect()
    }

    pub fn set_extras(&self, id: MessageId, extras: Option<String>) {
        if let Some(held) = self.all().get_mut(&id) {
            held.extras = extras;
        }
    }

    pub fn forget(&self, id: MessageId) {
        self.all().remove(&id);
    }

    /// The controls on `id`, for the one person who sees them.
    pub fn controls_for(
        &self,
        id: MessageId,
        person: UserId,
    ) -> Option<(UserId, Vec<ComponentRow>)> {
        let held = self.get(id).filter(|held| held.recipient_id == person)?;
        Some((held.message.author_id, held.message.components.clone()))
    }
}
