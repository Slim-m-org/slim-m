// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The settings, all from the environment. Without them the portal does not start.

use std::collections::HashSet;

use anyhow::{Context, bail, ensure};
use serde::Deserialize;

use crate::keys::Keys;
use crate::space::Space;

const DISCORD: &str = "https://discord.com";
const PRIVACY: &str = "https://slim-m.space/privacy";

/// What the environment says, before it is checked.
#[derive(Deserialize)]
pub struct Settings {
    /// `PORTAL_ADDRESS`: where people reach the portal, such as `https://id.example.com`.
    pub address: String,
    /// `PORTAL_KEYS`: signing keys from `slimm-portal new-key`, by commas. The first one signs.
    pub keys: String,
    pub discord_client_id: String,
    pub discord_client_secret: String,
    /// `PORTAL_BLOCKED`: Space hosts that are turned away, by commas.
    #[serde(default)]
    pub blocked: String,
    /// `PORTAL_TRUSTED_PROXY_HOPS`: how many proxies in front add to `X-Forwarded-For`.
    #[serde(default)]
    pub trusted_proxy_hops: usize,
    #[serde(default)]
    pub privacy_url: Option<String>,
    /// `PORTAL_DISCORD_URL`: only a test points this elsewhere.
    #[serde(default)]
    pub discord_url: Option<String>,
    /// `PORTAL_LOCAL_SPACES=on`: also answers to http on this machine, for tests.
    #[serde(default)]
    pub local_spaces: Option<String>,
}

/// The checked settings.
pub struct Config {
    pub address: String,
    pub keys: Keys,
    pub discord_client_id: String,
    pub discord_client_secret: String,
    pub discord_url: String,
    pub blocked: HashSet<String>,
    pub trusted_proxy_hops: usize,
    pub privacy_url: String,
    pub local_spaces: bool,
}

fn given(value: Option<String>) -> Option<String> {
    value.filter(|text| !text.trim().is_empty())
}

impl Config {
    pub fn from_env() -> anyhow::Result<Self> {
        let settings = envy::prefixed("PORTAL_").from_env::<Settings>();
        Self::check(settings.context("a PORTAL_ setting is missing or wrong")?)
    }

    pub fn check(settings: Settings) -> anyhow::Result<Self> {
        let local_spaces = match given(settings.local_spaces).as_deref() {
            None | Some("off") => false,
            Some("on") => true,
            Some(_) => bail!("PORTAL_LOCAL_SPACES is on or off"),
        };
        let address = Space::parse(&settings.address, local_spaces)
            .context("PORTAL_ADDRESS has to be an https address without a path")?;
        ensure!(
            settings.discord_client_secret.len() >= 16 && !settings.discord_client_id.is_empty(),
            "PORTAL_DISCORD_CLIENT_ID and PORTAL_DISCORD_CLIENT_SECRET are needed"
        );
        Ok(Self {
            address: address.origin,
            keys: Keys::read(&settings.keys)?,
            discord_client_id: settings.discord_client_id,
            discord_client_secret: settings.discord_client_secret,
            discord_url: given(settings.discord_url).unwrap_or_else(|| DISCORD.to_owned()),
            blocked: settings
                .blocked
                .split(',')
                .map(|host| host.trim().to_ascii_lowercase())
                .filter(|host| !host.is_empty())
                .collect(),
            trusted_proxy_hops: settings.trusted_proxy_hops,
            privacy_url: given(settings.privacy_url).unwrap_or_else(|| PRIVACY.to_owned()),
            local_spaces,
        })
    }
}
