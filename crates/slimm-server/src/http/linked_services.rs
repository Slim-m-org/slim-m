// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The other services this server's members can link their accounts at, by its settings.

use axum::{Extension, Router};

use super::linked_accounts::DiscordLinks;
use super::portal_link::PortalLinks;
use super::slack_link::SlackLinks;
use super::steam_link::SteamLinks;
use crate::config::Config;

/// Which other services members can link here.
#[derive(Clone)]
pub(crate) struct LinkedServices {
    pub(crate) discord: bool,
    pub(crate) slack: bool,
    /// Asked each time, because what it offers changes.
    pub(crate) portal: Option<PortalLinks>,
    pub(crate) steam: bool,
    pub(crate) managed: bool,
    pub(crate) claim: bool,
}

impl LinkedServices {
    /// For a server nobody can be in yet.
    pub(crate) fn none(config: &Config) -> Self {
        Self {
            discord: false,
            slack: false,
            portal: None,
            steam: false,
            managed: config.managed,
            claim: false,
        }
    }

    /// Reads the settings of each service and puts those that are set on `router`.
    pub(crate) fn mount(
        mut router: Router,
        config: &Config,
        steam: Option<SteamLinks>,
    ) -> anyhow::Result<(Router, Self)> {
        let discord = DiscordLinks::new(config)?;
        let slack = SlackLinks::new(config)?;
        let portal = PortalLinks::new(config)?;
        let links = Self {
            discord: discord.is_some(),
            slack: slack.is_some(),
            portal: portal.clone(),
            steam: steam.is_some(),
            managed: config.managed,
            claim: config.claim_token.is_some(),
        };
        if let Some(discord) = discord {
            router = router.layer(Extension(discord));
        }
        if let Some(portal) = portal {
            let asked = portal.clone();
            tokio::spawn(async move { asked.check().await });
            router = router.layer(Extension(portal));
        }
        if let Some(slack) = slack {
            router = router.layer(Extension(slack));
        }
        if let Some(steam) = steam {
            router = router.layer(Extension(steam));
        }
        Ok((router, links))
    }
}
