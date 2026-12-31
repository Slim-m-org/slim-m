// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The other services this server's members can link their accounts at, by its settings.

use axum::{Extension, Router};

use super::linked_accounts::DiscordLinks;
use super::portal_link::PortalLinks;
use super::slack_link::SlackLinks;
use super::steam_link::SteamLinks;
use crate::config::Config;
use crate::host_line::HostLine;

pub(super) fn owner_reset_url(line: Option<&HostLine>) -> Option<String> {
    line.and_then(HostLine::reset_url).map(str::to_owned)
}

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
    /// Where the owner gets back in, on a server whose host has a page for it.
    pub(crate) owner_reset_url: Option<String>,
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
            owner_reset_url: None,
        }
    }

    /// Reads the settings of each service and puts those that are set on `router`.
    pub(crate) fn mount(
        mut router: Router,
        config: &Config,
        steam: Option<SteamLinks>,
        line: Option<HostLine>,
    ) -> anyhow::Result<(Router, Self)> {
        let discord = DiscordLinks::new(config, line.as_ref())?;
        let slack = SlackLinks::new(config)?;
        let portal = PortalLinks::new(config)?;
        let links = Self {
            discord: discord.is_some(),
            slack: slack.is_some(),
            portal: portal.clone(),
            steam: steam.is_some(),
            managed: config.managed,
            claim: config.claim_token.is_some(),
            owner_reset_url: owner_reset_url(line.as_ref()),
        };
        if let Some(line) = line {
            router = router.layer(Extension(line));
        }
        if let Some(discord) = discord {
            router = router.layer(Extension(discord));
        }
        if let Some(portal) = portal {
            let asked = portal.clone();
            crate::blocking::detached(async move { asked.check().await });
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
