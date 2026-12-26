// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The settings, all from the environment. Without them the portal does not start.

use anyhow::{Context, bail, ensure};
use serde::Deserialize;
use slimm_slack_signin::SLACK;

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
    /// `PORTAL_DISCORD=on` and `PORTAL_SLACK=on`: what people can sign in with. Each needs its app.
    #[serde(default)]
    pub discord: Option<String>,
    #[serde(default)]
    pub discord_client_id: Option<String>,
    #[serde(default)]
    pub discord_client_secret: Option<String>,
    #[serde(default)]
    pub slack: Option<String>,
    #[serde(default)]
    pub slack_client_id: Option<String>,
    #[serde(default)]
    pub slack_client_secret: Option<String>,
    /// `PORTAL_BLOCKED`: Spaces that are turned away with every name below theirs, by commas.
    #[serde(default)]
    pub blocked: String,
    /// `PORTAL_TRUSTED_PROXY_HOPS`: how many proxies in front add to `X-Forwarded-For`.
    #[serde(default)]
    pub trusted_proxy_hops: usize,
    #[serde(default)]
    pub privacy_url: Option<String>,
    /// `PORTAL_DISCORD_URL` and `PORTAL_SLACK_URL`: only a test points these elsewhere.
    #[serde(default)]
    pub discord_url: Option<String>,
    #[serde(default)]
    pub slack_url: Option<String>,
    /// `PORTAL_LOCAL_SPACES=on`: also answers to http on this machine, for tests.
    #[serde(default)]
    pub local_spaces: Option<String>,
}

/// The official application at one service.
pub struct App {
    pub client_id: String,
    pub client_secret: String,
    pub url: String,
}

/// The checked settings.
pub struct Config {
    pub address: Space,
    pub keys: Keys,
    pub discord: Option<App>,
    pub slack: Option<App>,
    /// Hosts.
    pub blocked: Vec<String>,
    pub trusted_proxy_hops: usize,
    pub privacy_url: String,
    pub local_spaces: bool,
}

fn given(value: Option<String>) -> Option<String> {
    value.filter(|text| !text.trim().is_empty())
}

fn switch(name: &str, value: Option<String>) -> anyhow::Result<bool> {
    match given(value).as_deref() {
        None | Some("off") => Ok(false),
        Some("on") => Ok(true),
        Some(_) => bail!("{name} is on or off"),
    }
}

/// The application of a service that is on; without an id and a secret nothing starts.
fn app(
    name: &str,
    is_on: Option<String>,
    (id, secret): (Option<String>, Option<String>),
    url: String,
) -> anyhow::Result<Option<App>> {
    if !switch(name, is_on)? {
        return Ok(None);
    }
    let (Some(client_id), Some(client_secret)) = (given(id), given(secret)) else {
        bail!("{name}=on needs {name}_CLIENT_ID and {name}_CLIENT_SECRET");
    };
    Ok(Some(App {
        client_id,
        client_secret,
        url,
    }))
}

/// Takes a host or a whole address, and refuses what could never match.
fn blocked(text: &str) -> anyhow::Result<Vec<String>> {
    let entries = text.split(',').map(str::trim);
    entries
        .filter(|entry| !entry.is_empty())
        .map(|entry| {
            let bare = entry.trim_end_matches(['.', '/']);
            let address = match bare.contains("://") {
                true => bare.to_owned(),
                false => format!("https://{bare}"),
            };
            let space = Space::parse(&address, false);
            let space = space.with_context(|| format!("PORTAL_BLOCKED has a wrong entry: {entry}"));
            Ok(space?.host)
        })
        .collect()
}

impl Config {
    pub fn from_env() -> anyhow::Result<Self> {
        let settings = envy::prefixed("PORTAL_").from_env::<Settings>();
        Self::check(settings.context("a PORTAL_ setting is missing or wrong")?)
    }

    pub fn check(settings: Settings) -> anyhow::Result<Self> {
        let local_spaces = switch("PORTAL_LOCAL_SPACES", settings.local_spaces)?;
        let address = Space::parse(&settings.address, local_spaces)
            .context("PORTAL_ADDRESS has to be an https address without a path")?;
        let discord = app(
            "PORTAL_DISCORD",
            settings.discord,
            (settings.discord_client_id, settings.discord_client_secret),
            given(settings.discord_url).unwrap_or_else(|| DISCORD.to_owned()),
        )?;
        let slack = app(
            "PORTAL_SLACK",
            settings.slack,
            (settings.slack_client_id, settings.slack_client_secret),
            given(settings.slack_url).unwrap_or_else(|| SLACK.to_owned()),
        )?;
        ensure!(
            discord.is_some() || slack.is_some(),
            "PORTAL_DISCORD or PORTAL_SLACK has to be on"
        );
        Ok(Self {
            address,
            keys: Keys::read(&settings.keys)?,
            discord,
            slack,
            blocked: blocked(&settings.blocked)?,
            trusted_proxy_hops: settings.trusted_proxy_hops,
            privacy_url: given(settings.privacy_url).unwrap_or_else(|| PRIVACY.to_owned()),
            local_spaces,
        })
    }
}
