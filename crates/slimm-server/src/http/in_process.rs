// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Requests the server makes to its own routes, for the Discord-compatible API.
//!
//! That API is a second front for the same routes, so a bot meets the same
//! permission checks, hooks, limits and audit log whichever way it came in. The
//! caller is already authenticated, which it proves with a request extension:
//! nothing in a request from outside can set one.

use std::convert::Infallible;
use std::sync::{Arc, Mutex, PoisonError};

use axum::extract::FromRequestParts;
use axum::http::request::Parts;

use super::extract::user_limit_key;
use crate::ids::{ChannelCategoryId, ChannelId, UserId, WebhookId};
use crate::ratelimit::{Class, RateLimiter, RetryAfter};
use crate::store::{Moves, SessionContext};

/// Put on a request in place of an `Authorization` header.
#[derive(Clone)]
pub(crate) struct ActingAs {
    pub(crate) ctx: SessionContext,
    pub(crate) payer: Payer,
    pub(crate) meter: Arc<Meter>,
}

/// How many times the budget of one webhook all the webhooks of a bot have together.
const WEBHOOKS_TOGETHER: f64 = 3.0;

/// Whose budgets a request spends. A webhook has its own, because its address may be in other
/// hands than the bot's, and those must not be able to use up what the bot itself needs.
#[derive(Clone, Copy)]
pub(crate) enum Payer {
    Account(UserId),
    /// With the bot it was made for, if it was.
    Webhook(WebhookId, Option<UserId>),
}

impl Payer {
    pub(crate) fn key(self) -> String {
        match self {
            Self::Account(user) => user_limit_key(user),
            Self::Webhook(webhook, _) => format!("webhook:{webhook}"),
        }
    }

    pub(crate) fn pay(
        self,
        limiter: &RateLimiter,
        class: Class,
        cost: f64,
    ) -> Result<(), RetryAfter> {
        let own = self.key();
        limiter.admit_weighted(class, &own, cost)?;
        // Second, so that one webhook asking too often takes nothing from the others.
        match self {
            Self::Account(_) | Self::Webhook(_, None) => Ok(()),
            Self::Webhook(_, Some(bot)) => {
                let together = format!("webhooks-of:{bot}");
                let paid = limiter.admit_weighted(class, &together, cost / WEBHOOKS_TOGETHER);
                // The call is not made, so it must not cost this one the next.
                paid.inspect_err(|_| limiter.give_back(class, &own, cost))
            }
        }
    }
}

/// What the one message this request sends is to be, and no client can ask for.
#[derive(Clone, Default)]
pub(crate) struct SentAs {
    /// The name to show on it: a bot posting through its webhook.
    pub(crate) name: Option<String>,
    /// The picture to show on it, an address or one of our own by name.
    pub(crate) picture: Option<String>,
    /// Whether its links never get a preview.
    pub(crate) hides_previews: bool,
    /// Whether it mentions nobody, not even those in its thread.
    pub(crate) is_silent: bool,
    /// Whom it mentions, who come into the private thread it is posted in.
    pub(crate) mentioned: Vec<UserId>,
}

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

/// Whether a request was made by the server itself, as a handler's argument.
pub(crate) struct FromInside(pub(crate) bool);

impl<S: Sync> FromRequestParts<S> for FromInside {
    type Rejection = Infallible;

    async fn from_request_parts(parts: &mut Parts, _: &S) -> Result<Self, Infallible> {
        Ok(Self(is_inside(parts)))
    }
}

/// Whether the Discord-compatible API is asking, for a bot.
pub(super) fn is_inside(parts: &Parts) -> bool {
    acting_as(parts).is_some()
}

pub(super) fn acting_as(parts: &Parts) -> Option<&ActingAs> {
    parts.extensions.get::<ActingAs>()
}

/// Charges a request from inside for `class`; `None` for one that came from outside.
pub(super) fn pay(
    parts: &Parts,
    limiter: &RateLimiter,
    class: Class,
    cost: f64,
) -> Option<Result<(), RetryAfter>> {
    let inside = acting_as(parts)?;
    if inside.meter.free {
        return Some(Ok(()));
    }
    inside.meter.note(class);
    Some(inside.payer.pay(limiter, class, cost))
}

#[cfg(test)]
mod tests {
    use uuid::Uuid;

    use super::*;

    #[test]
    fn a_webhook_pays_nothing_for_a_call_all_of_them_together_may_not_make() {
        let limiter = RateLimiter::new();
        let bot = Some(UserId(Uuid::now_v7()));
        let class = Class::Upload;
        let (burst, _) = class.budget();
        let new = || Payer::Webhook(WebhookId(Uuid::now_v7()), bot);
        for _ in 0..WEBHOOKS_TOGETHER as usize {
            assert!(new().pay(&limiter, class, burst).is_ok());
        }
        let last = new();
        assert!(last.pay(&limiter, class, burst).is_err());
        assert_eq!(limiter.remaining(class, &last.key()), burst);
    }
}
