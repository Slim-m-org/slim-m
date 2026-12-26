// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The address of a Space: the only place an answer goes to, and the name the page shows.

use std::ops::Range;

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
    /// The part of `shown` somebody had to register, which says whose address it is.
    pub owned: Range<usize>,
}

/// Letters, digits and hyphens, which is what the name of a server on the internet is made of.
fn is_plain(name: &str) -> bool {
    let is_label = |label: &str| {
        let mut bytes = label.bytes();
        !label.is_empty() && bytes.all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    };
    name.contains('.') && name.split('.').all(is_label)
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
        let is_named = matches!(host, Host::Domain(name) if is_plain(name));
        let is_public = url.scheme() == "https" && is_named;
        ensure!(
            is_public || (local && is_local),
            "not a public https address"
        );
        let owned = match host {
            Host::Domain(name) => psl::domain_str(name).map_or(0, |owned| name.len() - owned.len()),
            _ => 0,
        };
        let host = host.to_string();
        let owned = owned..host.len();
        let shown = match url.port() {
            Some(port) => format!("{host}:{port}"),
            None => host.clone(),
        };
        let origin = format!("{}://{shown}", url.scheme());
        Ok(Self {
            origin,
            shown,
            host,
            owned,
        })
    }

    /// Where this Space takes an answer.
    pub fn answer_at(&self) -> String {
        format!("{}{ANSWER_PATH}", self.origin)
    }

    /// The same with these values in the address, for an answer that says nothing about a person.
    pub fn answer(&self, values: &[(&str, &str)]) -> String {
        let base = self.answer_at();
        Url::parse_with_params(&base, values).map_or(base, Into::into)
    }

    /// Whether this is `host` or a name below it.
    pub fn is_under(&self, host: &str) -> bool {
        let above = self.host.strip_suffix(host);
        above.is_some_and(|above| above.is_empty() || above.ends_with('.'))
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
            "https://chat.example.",
            "https://localhost.",
            "https://chat..example",
            "https://*.example",
            "https://a.b;frame-ancestors",
            "https://a.b,x.example",
            "https://a.b'\"&.example",
            "https://0x7f.1",
            "https://chat.example\\@evil.example",
            "https://\u{202e}abc.example",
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
    fn the_part_somebody_registered_is_known() {
        for (address, owned) in [
            (
                "https://chat.slim-m.space.evil.example:8443",
                "evil.example",
            ),
            ("https://chat.example.co.uk", "example.co.uk"),
            ("https://ann.github.io", "ann.github.io"),
            ("https://chat.example", "chat.example"),
        ] {
            let space = Space::parse(address, false).unwrap();
            assert_eq!(&space.shown[space.owned.clone()], owned);
        }
        let here = Space::parse("http://127.0.0.1:8080", true).unwrap();
        assert_eq!(&here.shown[here.owned.clone()], "127.0.0.1");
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
