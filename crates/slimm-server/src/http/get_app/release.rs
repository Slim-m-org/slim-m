// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Picks each system's download out of GitHub's release list.
//!
//! A release is public more than an hour before its files are uploaded, so
//! each system takes the newest release that already has what it needs.

use serde::Deserialize;
use url::Url;

use super::system::System;

/// The only addresses a visitor is ever sent to.
const ALLOWED_PREFIX: &str = "https://github.com/Slim-m-org/slim-m/releases/";
const TAG_PREFIX: &str = "client-v";

#[derive(Deserialize)]
struct Release {
    tag_name: String,
    #[serde(default)]
    draft: bool,
    #[serde(default)]
    prerelease: bool,
    #[serde(default)]
    html_url: String,
    #[serde(default)]
    assets: Vec<Asset>,
}

#[derive(Deserialize)]
struct Asset {
    name: String,
    browser_download_url: String,
    #[serde(default)]
    state: Option<String>,
}

#[derive(Clone, Default, Debug, PartialEq, Eq)]
pub(super) struct Downloads {
    windows: Option<String>,
    mac: Option<String>,
    linux: Option<String>,
    android: Option<String>,
}

impl Downloads {
    pub(super) fn url(&self, system: System) -> Option<&str> {
        match system {
            System::Windows => &self.windows,
            System::Mac => &self.mac,
            System::Linux => &self.linux,
            System::Android => &self.android,
        }
        .as_deref()
    }

    /// Keeps what an earlier list knew for any system this one says nothing about.
    pub(super) fn or(self, earlier: Downloads) -> Downloads {
        Downloads {
            windows: self.windows.or(earlier.windows),
            mac: self.mac.or(earlier.mac),
            linux: self.linux.or(earlier.linux),
            android: self.android.or(earlier.android),
        }
    }

    /// None when `body` is not a release list at all.
    pub(super) fn from_list(body: &[u8]) -> Option<Downloads> {
        let entries: Vec<serde_json::Value> = serde_json::from_slice(body).ok()?;
        let mut releases: Vec<([u64; 3], Release)> = entries
            .into_iter()
            .filter_map(|entry| serde_json::from_value::<Release>(entry).ok())
            .filter(|release| !release.draft && !release.prerelease)
            .filter_map(|release| {
                let version = version(release.tag_name.strip_prefix(TAG_PREFIX)?)?;
                Some((version, release))
            })
            .collect();
        releases.sort_by_key(|(version, _)| std::cmp::Reverse(*version));

        let newest = |system| {
            releases
                .iter()
                .find_map(|(_, release)| release.download(system))
        };
        Some(Downloads {
            windows: newest(System::Windows),
            mac: newest(System::Mac),
            linux: newest(System::Linux),
            android: newest(System::Android),
        })
    }
}

impl Release {
    fn download(&self, system: System) -> Option<String> {
        let version = self.tag_name.strip_prefix(TAG_PREFIX)?;
        let file = |name: String| self.asset(|asset| asset == name);
        match system {
            System::Windows => file(format!("slim-m-setup-{version}.exe")),
            System::Mac => file(format!("slim-m-client-{version}-macos.zip")),
            System::Android => file("slim-m-client-android-arm64-v8a.apk".to_owned()),
            // Three kinds of package, so the page that lists them, once all three are there.
            System::Linux => {
                for ending in [".rpm", ".flatpak", "-linux-amd64.tar.gz"] {
                    self.asset(|name| name.ends_with(ending))?;
                }
                allowed(&self.html_url)
            }
        }
    }

    fn asset(&self, wanted: impl Fn(&str) -> bool) -> Option<String> {
        self.assets
            .iter()
            .filter(|asset| asset.state.as_deref().is_none_or(|s| s == "uploaded"))
            .find(|asset| wanted(&asset.name))
            .and_then(|asset| allowed(&asset.browser_download_url))
    }
}

/// `url` as a browser would read it, if it stays among this repository's releases.
fn allowed(url: &str) -> Option<String> {
    let url = String::from(Url::parse(url).ok()?);
    url.starts_with(ALLOWED_PREFIX).then_some(url)
}

/// `X.Y.Z` as numbers, so that 0.158.1 outranks 0.9.0.
fn version(text: &str) -> Option<[u64; 3]> {
    let mut parts = text.split('.').map(|part| part.parse::<u64>().ok());
    let version = [parts.next()??, parts.next()??, parts.next()??];
    parts.next().is_none().then_some(version)
}
