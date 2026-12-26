// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the operator says about outbound addresses, read once: a setting cannot change while the
//! server runs, and a mistake in one is reported at startup instead of with every request.

use std::net::{IpAddr, Ipv6Addr};
use std::sync::OnceLock;

use super::{Cidr, is_lan, is_tailnet, unmapped};
use crate::net_guard::is_reserved;

/// The widest ranges an exception may name, so that a mistyped prefix opens nothing: 10.0.0.0/8
/// and fc00::/7 are the largest private ranges there are.
const WIDEST_V4: u8 = 8;
const WIDEST_V6: u8 = 7;

#[derive(Debug, Default)]
pub(super) struct Settings {
    /// `SLIMM_OUTBOUND_ALLOW`: open to a module with the local network approval.
    pub allowed: Vec<Cidr>,
    /// `SLIMM_LINK_PREVIEW_ALLOW`: never a neighbour, for anybody.
    pub public: Vec<Cidr>,
    /// `SLIMM_MODULE_LAN_DENY`.
    pub denied: Vec<Cidr>,
    /// `SLIMM_DIRECT_ADDRESSES` and `SLIMM_DOCKER_HOST_ADDRESS`: the machine this server runs on.
    pub host: Vec<Cidr>,
}

pub(super) fn settings() -> &'static Settings {
    static SETTINGS: OnceLock<Settings> = OnceLock::new();
    SETTINGS.get_or_init(|| Settings::from(|name| std::env::var(name).unwrap_or_default()))
}

impl Settings {
    fn from(variable: impl Fn(&str) -> String) -> Self {
        let list = |name| parse_list(name, &variable(name));
        let open = |name, may_open| parse_open(name, &variable(name), may_open);
        let mut host = list("SLIMM_DOCKER_HOST_ADDRESS");
        let direct = direct_hosts(&variable("SLIMM_DIRECT_ADDRESSES"));
        host.extend(direct.into_iter().map(Cidr::host));
        Self {
            allowed: open("SLIMM_OUTBOUND_ALLOW", can_be_opened),
            public: open("SLIMM_LINK_PREVIEW_ALLOW", |ip| !is_reserved(ip)),
            denied: list("SLIMM_MODULE_LAN_DENY"),
            host,
        }
    }
}

/// Whether the operator may open `ip` to a module at all: a public address, a private one or one
/// in Tailscale's IPv6 range, and never a cloud's metadata service.
pub(super) fn can_be_opened(ip: IpAddr) -> bool {
    let tailnet = matches!(ip, IpAddr::V6(v6) if is_tailnet(v6));
    (!is_reserved(ip) || is_lan(ip) || tailnet) && !is_cloud_metadata(ip)
}

/// The metadata services that clouds put into the private IPv6 range: AWS (`fd00:ec2::/32`) and
/// Google (`fd20:ce::254`). Their IPv4 forms are link-local.
pub(super) fn is_cloud_metadata(ip: IpAddr) -> bool {
    const GOOGLE: Ipv6Addr = Ipv6Addr::new(0xfd20, 0xce, 0, 0, 0, 0, 0, 0x254);
    matches!(ip, IpAddr::V6(v6) if v6 == GOOGLE || v6.segments()[..2] == [0xfd00, 0xec2])
}

fn entries(raw: &str) -> impl Iterator<Item = &str> {
    raw.split(',').map(str::trim).filter(|e| !e.is_empty())
}

/// Comma separated IPs or CIDRs; `setting` names them in the warning about a bad entry.
pub(super) fn parse_list(setting: &str, raw: &str) -> Vec<Cidr> {
    entries(raw)
        .filter_map(|entry| {
            let parsed = Cidr::parse(entry);
            if parsed.is_none() {
                tracing::warn!(entry, setting, "not an IP or CIDR; ignoring it");
            }
            parsed
        })
        .collect()
}

/// As [`parse_list`] for a setting that opens something, where a slip must not open more than
/// was meant.
pub(super) fn parse_open(setting: &str, raw: &str, may_open: fn(IpAddr) -> bool) -> Vec<Cidr> {
    parse_list(setting, raw)
        .into_iter()
        .filter(|cidr| {
            let entry = format!("{}/{}", cidr.network, cidr.prefix);
            let widest = if cidr.network.is_ipv4() {
                WIDEST_V4
            } else {
                WIDEST_V6
            };
            let problem = if cidr.prefix < widest {
                "this range is too wide to open; ignoring it"
            } else if !cidr.starts_at_its_network() {
                "a range has to start at its first address, as 10.0.0.0/24 does; ignoring it"
            } else if !may_open(cidr.network) {
                "this setting cannot open that address; ignoring it"
            } else {
                return true;
            };
            tracing::warn!(entry, setting, "{problem}");
            false
        })
        .collect()
}

/// The IP literal hosts of `SLIMM_DIRECT_ADDRESSES` (`host:port` entries): the docker host's own
/// LAN address, which a module must not reach through the server's container.
pub(super) fn direct_hosts(raw: &str) -> Vec<IpAddr> {
    raw.split(',')
        .filter_map(|entry| {
            let host = entry.trim().rsplit_once(':')?.0.trim_matches(['[', ']']);
            host.parse().ok().map(unmapped)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn allow(raw: &str) -> Vec<Cidr> {
        let of = |name: &str| {
            if name == "SLIMM_OUTBOUND_ALLOW" {
                raw
            } else {
                ""
            }
        };
        Settings::from(|name| of(name).to_owned()).allowed
    }

    #[test]
    fn addresses_and_ranges_of_both_families_are_read_and_spaces_do_not_matter() {
        let read =
            allow(" 192.168.122.0/24 ,, fd7a:115c:a1e0::/48,2606:4700::77 , ::ffff:10.0.0.5 ");
        let expected = [
            "192.168.122.0/24",
            "fd7a:115c:a1e0::/48",
            "2606:4700::77",
            "10.0.0.5",
        ];
        assert_eq!(read, expected.map(|text| Cidr::parse(text).unwrap()));
        assert_eq!(
            allow("10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, fc00::/7").len(),
            4
        );
    }

    #[test]
    fn a_slip_opens_nothing() {
        for raw in [
            "",
            " , ",
            "nas.local",
            "10.0.0.5 10.0.0.6",
            "10.0.0.5;10.0.0.6",
            "\"10.0.0.5\"",
            "10.0.0.5/",
            "10.0.0.0/33",
            "0.0.0.0/0",
            "::/0",
            "10.0.0.5/0",
            "192.168.1.5/3",
            "192.168.1.5/16",
            "fd12::5/12",
            "::ffff:0:0/96",
            "::ffff:10.0.0.0/64",
        ] {
            assert_eq!(allow(raw), [], "{raw:?}");
        }
    }

    #[test]
    fn what_can_never_be_opened_is_not_taken_in() {
        for raw in [
            "127.0.0.1",
            "127.0.0.0/8",
            "::1",
            "::ffff:127.0.0.1",
            "169.254.169.254",
            "169.254.0.0/16",
            "fe80::/10",
            "fd00:ec2::254",
            "fd20:ce::254",
            "100.100.100.200",
            "64:ff9b::a9fe:a9fe",
            "64:ff9b::/96",
            "2002:a9fe:a9fe::",
            "2001::1",
        ] {
            assert_eq!(allow(raw), [], "{raw:?}");
        }
    }

    #[test]
    fn only_public_addresses_can_be_opened_to_link_previews() {
        let raw = "2606:4700:aaaa:bb00::77, 192.168.1.5, fd12::5, fd7a:115c:a1e0::53";
        let settings = Settings::from(|name| match name {
            "SLIMM_LINK_PREVIEW_ALLOW" => raw.to_owned(),
            _ => String::new(),
        });
        assert_eq!(
            settings.public,
            [Cidr::parse("2606:4700:aaaa:bb00::77").unwrap()]
        );
        assert!(settings.allowed.is_empty());
    }
}
