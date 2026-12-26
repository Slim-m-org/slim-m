// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The address of a Space: the only place an answer goes to, and the name the page shows.

use anyhow::{Context, ensure};
use url::{Host, Url};

/// Where every Space takes the answer. Fixed, so that nobody can choose another path.
const ANSWER_PATH: &str = "/links/portal/callback";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Space {
    /// Scheme, host and port, as the proof names it.
    pub origin: String,
    /// Host and port in ASCII, so a look-alike letter shows as `xn--`.
    pub shown: String,
    pub host: String,
}

impl Space {
    /// Takes an https address of a named host and nothing else; with `local`, http on this machine too.
    pub fn parse(text: &str, local: bool) -> anyhow::Result<Self> {
        ensure!(text.len() <= 300, "the address is too long");
        let url = Url::parse(text).context("not an address")?;
        let bare = url.path() == "/" && url.query().is_none() && url.fragment().is_none();
        ensure!(
            bare && url.username().is_empty() && url.password().is_none(),
            "more than an address"
        );
        let host = url.host().context("no host")?;
        let is_local = match host {
            Host::Domain(name) => name == "localhost",
            Host::Ipv4(ip) => ip.is_loopback(),
            Host::Ipv6(ip) => ip.is_loopback(),
        };
        let is_named = matches!(host, Host::Domain(name) if name.contains('.'));
        let is_public = url.scheme() == "https" && is_named;
        ensure!(
            is_public || (local && is_local),
            "not a public https address"
        );
        let host = host.to_string();
        let shown = match url.port() {
            Some(port) => format!("{host}:{port}"),
            None => host.clone(),
        };
        let origin = format!("{}://{shown}", url.scheme());
        let host = host.trim_end_matches('.').to_owned();
        Ok(Self {
            origin,
            shown,
            host,
        })
    }

    /// The answer's address at this Space, with these values.
    pub fn answer(&self, values: &[(&str, &str)]) -> String {
        let base = format!("{}{ANSWER_PATH}", self.origin);
        Url::parse_with_params(&base, values).map_or(base, Into::into)
    }
}

#[cfg(test)]
mod tests {
    use super::Space;

    #[test]
    fn only_a_public_https_address_is_taken() {
        for wrong in [
            "http://chat.example",
            "https://chat.example/path",
            "https://chat.example/?a=b",
            "https://chat.example/#x",
            "https://discord.com@chat.example",
            "https://10.0.0.1",
            "https://[::1]",
            "https://localhost",
            "https://intranet",
            "javascript:alert(1)",
            "chat.example",
            "",
        ] {
            assert!(Space::parse(wrong, false).is_err(), "{wrong}");
        }
        let space = Space::parse("https://Chat.Example:8443/", false).unwrap();
        assert_eq!(space.origin, "https://chat.example:8443");
        assert_eq!(space.shown, "chat.example:8443");
    }

    #[test]
    fn a_look_alike_name_shows_in_ascii() {
        let space = Space::parse("https://ch\u{0430}t.example", false).unwrap();
        assert!(space.shown.starts_with("xn--"), "{}", space.shown);
        assert!(space.origin.is_ascii());
    }

    #[test]
    fn this_machine_only_when_asked_for() {
        assert!(Space::parse("http://localhost:8080", true).is_ok());
        assert!(Space::parse("http://chat.example", true).is_err());
    }

    #[test]
    fn the_answer_goes_to_one_path() {
        let space = Space::parse("https://chat.example", false).unwrap();
        assert_eq!(
            space.answer(&[("state", "a&b")]),
            "https://chat.example/links/portal/callback?state=a%26b"
        );
    }
}
