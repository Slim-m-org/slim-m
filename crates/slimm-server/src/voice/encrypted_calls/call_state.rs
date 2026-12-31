// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What one running call holds: its cards, the sealed keys between them and the cards replaced.

use std::collections::{HashMap, VecDeque};
use std::sync::Arc;
use std::time::Instant;

use super::{CallKeys, GRACE, KeyRefusal, Person, REPLACED_KEPT, RunningCall, VouchedCard};
use crate::ids::UserId;
use crate::voice::call_card::{CardId, SealedKey};

pub(super) struct Holder {
    pub(super) card: Arc<VouchedCard>,
    pub(super) since: Instant,
    pub(super) number: u32,
}

pub(super) struct Call {
    pub(super) call: RunningCall,
    /// When it last had somebody, or a token for it was asked for; `None` once everybody left.
    pub(super) touched: Option<Instant>,
    /// Set for a call from before a restart, whose cards come back one by one.
    pub(super) resumed: Option<Instant>,
    pub(super) holders: HashMap<UserId, Holder>,
    /// By sender and receiver.
    pub(super) sealed: HashMap<(UserId, UserId), SealedKey>,
    /// Cards whose place a later one of the same member took; none of them comes back.
    pub(super) replaced: HashMap<UserId, VecDeque<CardId>>,
}

impl Call {
    pub(super) fn new(call: RunningCall, now: Instant) -> Self {
        Self {
            call,
            touched: Some(now),
            resumed: None,
            holders: HashMap::new(),
            sealed: HashMap::new(),
            replaced: HashMap::new(),
        }
    }

    pub(super) fn is_recent(&self, now: Instant) -> bool {
        self.touched
            .is_some_and(|at| now.saturating_duration_since(at) < GRACE)
    }

    pub(super) fn drop_holder(&mut self, user: UserId) -> Option<Holder> {
        let gone = self.holders.remove(&user)?;
        self.sealed
            .retain(|(from, to), _| *from != user && *to != user);
        Some(gone)
    }

    pub(super) fn remember_replaced(&mut self, user: UserId, card: CardId) {
        let cards = self.replaced.entry(user).or_default();
        if cards.len() == REPLACED_KEPT {
            cards.pop_front();
        }
        cards.push_back(card);
    }

    pub(super) fn is_replaced(&self, user: UserId, card: &CardId) -> bool {
        self.replaced
            .get(&user)
            .is_some_and(|cards| cards.contains(card))
    }

    pub(super) fn is_mine(&self, user: UserId, card: &CardId) -> bool {
        self.check_card(user, card).is_ok()
    }

    pub(super) fn check_card(&self, user: UserId, card: &CardId) -> Result<(), KeyRefusal> {
        match self.holders.get(&user) {
            Some(holder) if holder.card.id == *card => Ok(()),
            Some(_) => Err(KeyRefusal::Replaced),
            None if self.is_replaced(user, card) => Err(KeyRefusal::Replaced),
            None => Err(KeyRefusal::NoCard),
        }
    }

    pub(super) fn keys_for(&self, user: UserId, now: Instant) -> CallKeys {
        let kept = |from: &UserId| self.sealed.get(&(*from, user)).copied();
        CallKeys {
            call_id: self.call.call_id,
            people: self
                .holders
                .values()
                .map(|h| Person {
                    card: h.card.clone(),
                    number: h.number,
                })
                .collect(),
            sealed: self
                .holders
                .iter()
                .filter_map(|(from, h)| Some((h.card.id, kept(from)?)))
                .collect(),
            is_complete: self
                .resumed
                .is_none_or(|at| now.saturating_duration_since(at) >= GRACE),
        }
    }
}
