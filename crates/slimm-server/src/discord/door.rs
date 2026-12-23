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
use super::sign_in::{Said, sign_in};
use crate::http::in_process::Payer;
use crate::http::user_limit_key;
use crate::http::ws::bridge;
use crate::ids::UserId;
use crate::ratelimit::Class;
use crate::store::SessionContext;

impl Discord {
    /// Signs a bot in, or `None` when the token is not good.
    pub(crate) async fn sign_in(&self, token: &str) -> anyhow::Result<Option<SessionContext>> {
        let said = Said::from(token);
        let found = sign_in(&self.app.store, said.clone()).await?;
        self.known_tokens.note(&said, found.is_some());
        Ok(found)
    }

    /// Refuses a token nobody signed in with lately from an address that has shown too many bad
    /// ones, before it is looked up.
    pub(crate) fn refuse_stranger(&self, parts: &Parts, token: &str) -> Answer<()> {
        match self.known_tokens.has(&token.into()) {
            true => Ok(()),
            false => self.refuse_guesser(parts),
        }
    }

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
        self.charge_many(payer, class, 1)
    }

    /// Charges for `count` of them at once, or for none. More than the budget ever holds costs all
    /// of it, for the call could never be made otherwise.
    pub(crate) fn charge_many(&self, payer: Payer, class: Class, count: usize) -> Answer<()> {
        let cost = (count as f64).clamp(1.0, class.budget().0);
        let paid = payer.pay(&self.app.limiter, class, cost);
        paid.map_err(|needed| {
            let key = payer.key();
            // What a bot's webhooks have together may be what is used up.
            let is_its_own = self.app.limiter.remaining(class, &key) < cost;
            Fault::Limited {
                retry_after: match is_its_own {
                    true => self.wait_for(class, &key, cost),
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
        self.wait_for(class, key, 1.0)
    }

    /// How long until it has `cost` of them.
    pub(crate) fn wait_for(&self, class: Class, key: &str, cost: f64) -> f64 {
        let missing = cost - self.app.limiter.remaining(class, key);
        (missing / class.budget().1).max(0.05)
    }
}
