// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What every call costs before anything is looked up for it, whatever comes of it.
//!
//! The native budgets a call is held to as well are spent by the native routes, so a call
//! that is refused before it gets there would be free without this.

use axum::http::request::Parts;
use slimm_discord::error::Code;

use super::Discord;
use super::fault::{Answer, Fault};
use super::interactions::Pass;
use crate::http::user_limit_key;
use crate::http::ws::bridge;
use crate::ids::{UserId, WebhookId};
use crate::ratelimit::Class;

impl Discord {
    /// Charges a bot that has signed in for one call.
    pub(crate) fn admit(&self, bot: UserId) -> Answer<()> {
        let key = user_limit_key(bot);
        let paid = self.app.limiter.admit(Class::BotCall, &key);
        paid.map_err(|_| Fault::Flooded {
            retry_after: self.wait(Class::BotCall, &key),
        })
    }

    /// Charges one interaction for a call that answers it. The bot's other calls go on.
    pub(crate) fn admit_answer(&self, pass: &Pass) -> Answer<()> {
        let key = format!("interaction:{}", pass.wire_id);
        let paid = self.app.limiter.admit(Class::BotAnswer, &key);
        paid.map_err(|_| Fault::Limited {
            retry_after: self.wait(Class::BotAnswer, &key),
        })
    }

    /// Charges a webhook for a call with its token. The bot it posts as goes on with its own.
    pub(crate) fn admit_webhook(&self, id: WebhookId) -> Answer<()> {
        let key = format!("webhook:{id}");
        let paid = self.app.limiter.admit(Class::BotAnswer, &key);
        paid.map_err(|_| Fault::Limited {
            retry_after: self.wait(Class::BotAnswer, &key),
        })
    }

    /// Charges an address for a file, which is fetched without a token.
    pub(crate) fn admit_file(&self, parts: &Parts) -> Answer<()> {
        let address = bridge::address(parts, &self.app);
        let paid = self.app.limiter.admit(Class::BotFile, &address);
        paid.map_err(|_| Fault::Limited {
            retry_after: self.wait(Class::BotFile, &address),
        })
    }

    /// Charges an address for a token that is not good, and says `refusal` for as long as it
    /// has not tried too many.
    pub(crate) fn refuse(&self, parts: &Parts, refusal: Code) -> Fault {
        let address = bridge::address(parts, &self.app);
        match self.app.limiter.admit(Class::BotRefusal, &address) {
            Ok(()) => refusal.into(),
            Err(_) => Fault::Flooded {
                retry_after: self.wait(Class::BotRefusal, &address),
            },
        }
    }

    /// How long until `key` has a token of `class` again.
    pub(crate) fn wait(&self, class: Class, key: &str) -> f64 {
        let missing = 1.0 - self.app.limiter.remaining(class, key);
        (missing / class.budget().1).max(0.05)
    }
}
