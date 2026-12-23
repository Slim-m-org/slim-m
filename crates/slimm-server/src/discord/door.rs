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
use crate::http::in_process::Payer;
use crate::http::user_limit_key;
use crate::http::ws::bridge;
use crate::ids::UserId;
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

    /// Charges whoever pays for a call of this class.
    pub(crate) fn charge(&self, payer: Payer, class: Class) -> Answer<()> {
        let paid = payer.pay(&self.app.limiter, class, 1.0);
        paid.map_err(|needed| {
            let key = payer.key();
            // What a bot's webhooks have together may be what is used up.
            let is_its_own = self.app.limiter.remaining(class, &key) < 1.0;
            Fault::Limited {
                retry_after: match is_its_own {
                    true => self.wait(class, &key),
                    false => needed.0 as f64,
                },
            }
        })
    }

    /// Refuses an address that has shown too many tokens that are not good, before anything is
    /// looked up for the next one.
    pub(crate) fn refuse_guesser(&self, parts: &Parts) -> Answer<()> {
        let address = bridge::address(parts, &self.app);
        match self.app.limiter.exhausted(Class::BotRefusal, &address) {
            false => Ok(()),
            true => Err(Fault::Flooded {
                retry_after: self.wait(Class::BotRefusal, &address),
            }),
        }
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
