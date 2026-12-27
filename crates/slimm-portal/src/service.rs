// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The two services people can sign in with, each on or off by itself.

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use serde::{Deserialize, Serialize};
use sha2::{Digest as _, Sha256};
use slimm_slack_signin::SlackApp;

use crate::config::{App, Config};
use crate::discord::Discord;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Service {
    Discord,
    Slack,
}

impl Service {
    pub const ALL: [Self; 2] = [Self::Discord, Self::Slack];

    /// Its name in addresses and proofs.
    pub const fn name(self) -> &'static str {
        match self {
            Self::Discord => "discord",
            Self::Slack => "slack",
        }
    }

    pub const fn label(self) -> &'static str {
        match self {
            Self::Discord => "Discord",
            Self::Slack => "Slack",
        }
    }

    /// What the Space gets to know.
    pub const fn told(self) -> &'static str {
        match self {
            Self::Discord => "your Discord id and name",
            Self::Slack => "your Slack name, the name of your workspace and the ids of both",
        }
    }
}

/// What a proof says of a person.
pub struct Person {
    pub id: String,
    pub username: Option<String>,
    pub name: Option<String>,
    /// The name of the Slack workspace.
    pub workspace: Option<String>,
}

/// The official applications that are switched on.
pub struct Services {
    discord: Option<Discord>,
    slack: Option<SlackApp>,
}

/// Ties Slack's answer to the visit whose sealed state it is made from.
fn nonce_of(state: &str) -> String {
    URL_SAFE_NO_PAD.encode(Sha256::digest(format!("slack-nonce:{state}")))
}

fn slack(app: &App, back: &str) -> anyhow::Result<SlackApp> {
    SlackApp::at(&app.url, (&app.client_id, &app.client_secret), back)
}

impl Services {
    pub fn new(config: &Config) -> anyhow::Result<Self> {
        let back = format!("{}/callback", config.address.origin);
        let discord = config.discord.as_ref().map(|app| Discord::new(app, &back));
        let slack = config.slack.as_ref().map(|app| slack(app, &back));
        Ok(Self {
            discord: discord.transpose()?,
            slack: slack.transpose()?,
        })
    }

    /// Where the page's form may lead, for its content policy; `None` when the service is off.
    pub fn address(&self, service: Service) -> Option<&str> {
        match service {
            Service::Discord => self.discord.as_ref().map(Discord::address),
            Service::Slack => self.slack.as_ref().map(SlackApp::address),
        }
    }

    pub fn offered(&self) -> Vec<&'static str> {
        let all = Service::ALL.into_iter();
        all.filter(|service| self.address(*service).is_some())
            .map(Service::name)
            .collect()
    }

    /// Where the browser goes to sign in.
    pub fn sign_in(&self, service: Service, state: &str) -> Option<String> {
        match service {
            Service::Discord => Some(self.discord.as_ref()?.sign_in(state)),
            Service::Slack => Some(self.slack.as_ref()?.sign_in(state, &nonce_of(state))),
        }
    }

    pub async fn person(
        &self,
        service: Service,
        (code, state): (&str, &str),
        now: u64,
    ) -> anyhow::Result<Person> {
        let is_off = || anyhow::anyhow!("switched off meanwhile");
        match service {
            Service::Discord => self.discord.as_ref().ok_or_else(is_off)?.person(code).await,
            Service::Slack => {
                let slack = self.slack.as_ref().ok_or_else(is_off)?;
                let nonce = nonce_of(state);
                let who = slack.person(code, &nonce, now.cast_signed());
                let who = who.await?;
                Ok(Person {
                    id: format!("{}:{}", who.team, who.user),
                    username: None,
                    name: who.name,
                    workspace: who.workspace,
                })
            }
        }
    }
}
