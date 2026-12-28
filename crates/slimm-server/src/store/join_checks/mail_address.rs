// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A mail address as somebody typed it, and the one spelling that stands for its mailbox.

use std::fmt;

const LONGEST: usize = 254;
const LONGEST_LOCAL: usize = 64;

/// An address to send to once. Printing one shows nothing of it.
#[derive(Clone, PartialEq, Eq)]
pub struct MailAddress {
    to: String,
    mailbox: String,
}

impl fmt::Debug for MailAddress {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("MailAddress(..)")
    }
}

impl MailAddress {
    /// Takes the plain form `name@example.org`. Quoted names, address literals and names outside
    /// ASCII are refused: hardly anybody has one, and each is a way into the mail's own commands.
    pub fn parse(raw: &str) -> Option<Self> {
        let raw = raw.trim();
        if raw.len() > LONGEST {
            return None;
        }
        let (local, domain) = raw.rsplit_once('@')?;
        if !is_plain_local(local) {
            return None;
        }
        let domain = plain_domain(domain)?;
        let to = format!("{local}@{domain}");
        if to.len() > LONGEST {
            return None;
        }
        Some(Self {
            mailbox: mailbox(local, &domain),
            to,
        })
    }

    pub fn to(&self) -> &str {
        &self.to
    }

    /// What two spellings of one mailbox share: no tag after a plus, no capitals, and at Google,
    /// which ignores them, no dots.
    pub(super) fn mailbox(&self) -> &str {
        &self.mailbox
    }
}

fn is_plain_local(local: &str) -> bool {
    let is_allowed = |b: u8| b.is_ascii_alphanumeric() || b"!#$%&'*+-/=?^_`{|}~.".contains(&b);
    (1..=LONGEST_LOCAL).contains(&local.len())
        && local.bytes().all(is_allowed)
        && local.split('.').all(|part| !part.is_empty())
}

fn plain_domain(raw: &str) -> Option<String> {
    let raw = raw.strip_suffix('.').unwrap_or(raw);
    let Ok(url::Host::Domain(domain)) = url::Host::parse(raw) else {
        return None;
    };
    let is_label = |label: &str| {
        (1..=63).contains(&label.len())
            && !label.starts_with('-')
            && !label.ends_with('-')
            && label
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-')
    };
    let is_plain = domain.contains('.') && domain.split('.').all(is_label);
    is_plain.then_some(domain)
}

fn mailbox(local: &str, domain: &str) -> String {
    let local = local.to_ascii_lowercase();
    let name = match local.split_once('+') {
        Some((name, _)) if !name.is_empty() => name,
        _ => local.as_str(),
    };
    match domain {
        "gmail.com" | "googlemail.com" => format!("{}@gmail.com", name.replace('.', "")),
        _ => format!("{name}@{domain}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mailbox_of(raw: &str) -> String {
        MailAddress::parse(raw).unwrap().mailbox
    }

    #[test]
    fn spellings_of_one_mailbox_are_one() {
        for raw in [
            "Ada.Love@Gmail.com",
            "adalove+x@googlemail.com",
            " a.d.a.l.o.v.e+y+z@gmail.com. ",
        ] {
            assert_eq!(mailbox_of(raw), "adalove@gmail.com", "{raw}");
        }
        assert_eq!(mailbox_of("Ada+news@Example.ORG"), "ada@example.org");
    }

    #[test]
    fn a_dot_counts_everywhere_else_and_a_name_that_starts_with_a_plus_stays() {
        assert_ne!(mailbox_of("a.b@example.org"), mailbox_of("ab@example.org"));
        assert_eq!(mailbox_of("+a@example.org"), "+a@example.org");
    }

    #[test]
    fn the_mail_goes_to_the_address_as_it_was_typed() {
        let typed = MailAddress::parse("Ada.Love+slim@Example.org").unwrap();
        assert_eq!(typed.to(), "Ada.Love+slim@example.org");
    }

    #[test]
    fn a_domain_in_another_script_is_one_domain() {
        assert_eq!(
            mailbox_of("a@b\u{fc}cher.example"),
            mailbox_of("a@xn--bcher-kva.example")
        );
    }

    #[test]
    fn anything_that_could_say_more_than_an_address_is_refused() {
        for raw in [
            "",
            "ada",
            "@example.org",
            "ada@",
            "ada@localhost",
            "ada@[127.0.0.1]",
            "ada@127.0.0.1",
            "ada@exa mple.org",
            "\"ada\"@example.org",
            "ada@example.org\r\nRCPT TO:<eve@example.org>",
            "ada\r\n@example.org",
            "ada,eve@example.org",
            "a@b@example.org",
            "<ada@example.org>",
            ".ada@example.org",
            "ada..love@example.org",
            "ad\u{e4}@example.org",
            "ada@-example.org",
        ] {
            assert!(MailAddress::parse(raw).is_none(), "{raw:?}");
        }
        let long = format!("{}@example.org", "a".repeat(65));
        assert!(MailAddress::parse(&long).is_none());
    }

    #[test]
    fn an_address_never_shows_in_a_log() {
        let address = MailAddress::parse("ada@example.org").unwrap();
        assert!(!format!("{address:?}").contains("ada"));
    }
}
