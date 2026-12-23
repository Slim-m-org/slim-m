// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Helpers beside the [`Event`] enum, kept out of `event.rs` for its size budget.

use super::event::Event;
use crate::ids::UserId;

/// Each emoji with who reacted and when, as `ReactionsChanged` carries it.
pub type Reactors = Vec<(String, Vec<(UserId, i64)>)>;

/// One reaction that came or went: whose, which emoji, and which way.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReactionMoved {
    pub emoji: String,
    pub user_id: UserId,
    pub added: bool,
}

/// What a `ReactionsChanged` is about.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ReactionChange {
    One(ReactionMoved),
    /// A moderator cleared all of them, or all of one emoji.
    Cleared {
        emoji: Option<String>,
        /// Everybody whose reaction went, once per emoji.
        gone: Vec<ReactionMoved>,
    },
}

impl ReactionChange {
    pub fn each(&self) -> &[ReactionMoved] {
        match self {
            Self::One(moved) => std::slice::from_ref(moved),
            Self::Cleared { gone, .. } => gone,
        }
    }
}

/// One voter's ballot after a `PollVoted`: their positions, best first (one on an ordinary poll).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CastBallot {
    pub user_id: UserId,
    pub ranking: Vec<i64>,
}

impl Event {
    /// `user_id`'s presence moved; every connection resolves what its own user may be told.
    pub fn presence_changed(user_id: UserId) -> Event {
        Event::PresenceChanged(super::PresenceChange::of(user_id))
    }

    /// `user_id` chose a new visibility; unlike [`Event::presence_changed`] it still reaches viewers when the new choice is hidden.
    pub fn visibility_switched(user_id: UserId) -> Event {
        Event::PresenceChanged(super::PresenceChange::switch(user_id))
    }

    /// The event without any moderation stamp.
    pub fn into_inner(self) -> Event {
        match self {
            Event::Stamped { event, .. } => *event,
            other => other,
        }
    }
}
