// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Requests the server makes to its own routes, for the Discord-compatible API.
//!
//! That API is a second front for the same routes, so a bot meets the same
//! permission checks, hooks, limits and audit log whichever way it came in. The
//! caller is already authenticated, which it proves with a request extension:
//! nothing in a request from outside can set one.

use std::sync::{Arc, Mutex, PoisonError};

use axum::http::request::Parts;

use crate::ids::{ChannelCategoryId, ChannelId, UserId};
use crate::ratelimit::Class;
use crate::store::{Moves, SessionContext};

/// Put on a request in place of an `Authorization` header.
#[derive(Clone)]
pub(crate) struct ActingAs {
    pub(crate) ctx: SessionContext,
    pub(crate) meter: Arc<Meter>,
}

/// The name to show on the one message this request sends: a bot posting through its webhook.
#[derive(Clone)]
pub(crate) struct PostedUnder(pub(crate) String);

/// Whom a bot's message mentions, who come into the private thread it is posted in.
#[derive(Clone)]
pub(crate) struct Mentioned(pub(crate) Vec<UserId>);

/// The few that a request for a new order moves, in place of the whole order it would name.
#[derive(Clone)]
pub(crate) enum Moving {
    Channels(Moves<ChannelId>),
    Categories(Moves<ChannelCategoryId>),
}

/// Which budgets one outer call was charged to.
#[derive(Default)]
pub(crate) struct Meter {
    /// Set for the lookups around the call itself, which its caller never asked for.
    free: bool,
    charged: Mutex<Option<Class>>,
}

impl Meter {
    pub(crate) fn free() -> Self {
        Self {
            free: true,
            ..Self::default()
        }
    }

    /// The class charged last, for the caller's rate limit headers.
    pub(crate) fn charged(&self) -> Option<Class> {
        *self.charged.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub(crate) fn note(&self, class: Class) {
        *self.charged.lock().unwrap_or_else(PoisonError::into_inner) = Some(class);
    }
}

/// Whether the Discord-compatible API is asking, for a bot.
pub(super) fn is_inside(parts: &Parts) -> bool {
    acting_as(parts).is_some()
}

pub(super) fn acting_as(parts: &Parts) -> Option<&ActingAs> {
    parts.extensions.get::<ActingAs>()
}

/// Whether `class` is not to be charged for this request; notes it on the meter otherwise.
pub(super) fn is_free(parts: &Parts, class: Class) -> bool {
    let Some(inside) = acting_as(parts) else {
        return false;
    };
    if !inside.meter.free {
        inside.meter.note(class);
    }
    inside.meter.free
}
