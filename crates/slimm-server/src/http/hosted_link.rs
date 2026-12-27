// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Linking Discord on a server that somebody hosts for others: the application's secret stays with
//! the host, whose pages ask Discord and send the browser back with a statement this server can check.

use anyhow::Context;
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as BASE64;
use hmac::{Hmac, Mac};
use serde::Deserialize;
use sha2::Sha256;

use super::link_proof::{CallbackQuery, Service};
use super::linked_accounts::DiscordUser;
use crate::config::Config;

const LONGEST_STATEMENT: usize = 4096;

pub(super) struct Host {
    /// Where a member goes to say who they are; it names this Space already.
    url: url::Url,
    /// `SLIMM_MOVE_GATE_KEY`, which only the host and this server have.
    key: String,
}

#[derive(Deserialize)]
struct Statement {
    /// The word it was asked with, so that it is good for that one link.
    state: String,
    who: DiscordUser,
}

impl Host {
    pub fn new(config: &Config) -> anyhow::Result<Option<Self>> {
        let (Some(url), Some(key)) = (&config.discord_link_url, &config.move_gate_key) else {
            return Ok(None);
        };
        Ok(Some(Self {
            url: url::Url::parse(url)?,
            key: key.clone(),
        }))
    }

    pub fn way(&self, state: &str) -> String {
        let mut url = self.url.clone();
        url.query_pairs_mut().append_pair("state", state);
        url.into()
    }

    /// Reads what [`as_code`] made.
    pub fn read(&self, state: &str, code: &str) -> anyhow::Result<DiscordUser> {
        let (who, proof) = code.split_once('.').context("no proof")?;
        let mut mac = Hmac::<Sha256>::new_from_slice(self.key.as_bytes())?;
        mac.update(format!("who.{who}").as_bytes());
        mac.verify_slice(&BASE64.decode(proof)?)?;
        let said: Statement = serde_json::from_slice(&BASE64.decode(who)?)?;
        anyhow::ensure!(said.state == state, "it was made for another link");
        Ok(said.who)
    }
}

/// The statement and its proof as the one code that comes back from any other service.
pub(super) fn as_code(service: Service, query: CallbackQuery) -> (Service, CallbackQuery) {
    let said = query.who.as_deref().zip(query.proof.as_deref());
    let code = said.map(|(who, proof)| format!("{who}.{proof}"));
    let service = Service {
        longest_code: LONGEST_STATEMENT,
        ..service
    };
    (service, CallbackQuery { code, ..query })
}
