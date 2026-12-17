// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The manifest's `web_app` block (decision 0149): one self-contained HTML page, pinned by sha256,
//! that the client opens inside the app next to a realtime room.

use std::collections::HashSet;

use serde::Deserialize;

use super::{MAX_LONG_FIELD, ManifestError, artifact_path, bounded, is_sha256_hex, malformed};

/// The host capability a module needs to ship a web app.
pub(in crate::http) const WEB_APP: &str = "web.app";
/// The add-on API level that introduced it.
const MIN_ADDON_API: i64 = 8;
const MAX_TITLE: usize = 40;
const DEFAULT_PLAYERS: u32 = 16;
const MAX_PLAYERS: i64 = 32;
/// The one file name a page may have.
const PAGE_NAME: &str = "app.html";
/// Largest page this server will fetch and store.
pub(in crate::http) const MAX_PAGE_BYTES: usize = 8 * 1024 * 1024;

#[derive(Deserialize)]
pub(super) struct RawWebApp {
    title: String,
    #[serde(default)]
    permission: Option<String>,
    #[serde(default)]
    max_players: Option<i64>,
    #[serde(default)]
    shared_data: bool,
    artifact: RawPage,
}

#[derive(Deserialize)]
struct RawPage {
    path: String,
    sha256: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(in crate::http) struct ManifestWebApp {
    pub(in crate::http) title: String,
    pub(in crate::http) permission: Option<String>,
    pub(in crate::http) max_players: u32,
    /// Whether the page may keep data every member who can open it can read.
    pub(in crate::http) shared_data: bool,
    pub(in crate::http) path: String,
    pub(in crate::http) sha256: String,
}

/// `web.app` and the block come together, with `addon_api` 8 or higher.
pub(super) fn validate(
    raw: Option<RawWebApp>,
    capabilities: &[String],
    addon_api: i64,
    permission_keys: &HashSet<String>,
) -> Result<Option<ManifestWebApp>, ManifestError> {
    let declares = capabilities.iter().any(|c| c == WEB_APP);
    let Some(raw) = raw else {
        if declares {
            return Err(malformed("the web.app capability needs a web_app block"));
        }
        return Ok(None);
    };
    if !declares {
        return Err(malformed(
            "web_app is only meaningful with the web.app capability",
        ));
    }
    if addon_api < MIN_ADDON_API {
        return Err(malformed("web.app needs \"addon_api\": 8 or higher"));
    }
    let title = bounded(&raw.title, MAX_TITLE, "web_app.title")?;
    let permission = raw.permission.map(|p| p.trim().to_owned());
    if let Some(key) = &permission
        && !permission_keys.contains(key)
    {
        return Err(malformed(
            "web_app.permission must name one of the module's own permissions",
        ));
    }
    let max_players = match raw.max_players {
        None => DEFAULT_PLAYERS,
        Some(n) if (1..=MAX_PLAYERS).contains(&n) => u32::try_from(n).unwrap_or(DEFAULT_PLAYERS),
        Some(_) => return Err(malformed("web_app.max_players must be 1 to 32")),
    };
    let path = raw.artifact.path;
    let named_right = path.rsplit('/').next() == Some(PAGE_NAME);
    if path.len() > MAX_LONG_FIELD || !artifact_path::is_plain_relative_path(&path) || !named_right
    {
        return Err(malformed(
            "web_app.artifact.path is not a safe relative path ending in app.html",
        ));
    }
    if !is_sha256_hex(&raw.artifact.sha256) {
        return Err(malformed(
            "web_app.artifact.sha256 must be 64 hex characters",
        ));
    }
    Ok(Some(ManifestWebApp {
        title,
        permission,
        max_players,
        shared_data: raw.shared_data,
        path,
        sha256: raw.artifact.sha256,
    }))
}
