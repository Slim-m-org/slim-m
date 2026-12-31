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
use crate::host_line::HostLine;

const LONGEST_STATEMENT: usize = 4096;

pub(super) struct Host {
    /// Where a member goes to say who they are; it names this Space already.
    url: url::Url,
    /// The word of the host on the line, else `SLIMM_MOVE_GATE_KEY`.
    key: String,
    is_on_line: bool,
}

#[derive(Deserialize)]
struct Statement {
    /// The word it was asked with, so that it is good for that one link.
    state: String,
    who: DiscordUser,
}

impl Host {
    pub fn new(config: &Config, line: Option<&HostLine>) -> anyhow::Result<Option<Self>> {
        let key = match line {
            Some(line) => Some(line.vouching_key()),
            None => config.move_gate_key.as_deref(),
        };
        let (Some(url), Some(key)) = (&config.discord_link_url, key) else {
            return Ok(None);
        };
        Ok(Some(Self {
            url: url::Url::parse(url)?,
            key: key.to_owned(),
            is_on_line: line.is_some(),
        }))
    }

    pub fn way(&self, state: &str) -> String {
        let mut url = self.url.clone();
        url.query_pairs_mut().append_pair("state", state);
        url.into()
    }

    /// The statement and the proof that counts here, as the one code that comes back from any
    /// other service.
    pub fn as_code(&self, service: Service, query: CallbackQuery) -> (Service, CallbackQuery) {
        let proof = match self.is_on_line {
            true => &query.host_proof,
            false => &query.proof,
        };
        let said = query.who.as_deref().zip(proof.as_deref());
        let code = said.map(|(who, proof)| format!("{who}.{proof}"));
        let service = Service {
            longest_code: LONGEST_STATEMENT,
            ..service
        };
        (service, CallbackQuery { code, ..query })
    }

    /// Reads what [`Self::as_code`] made.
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
