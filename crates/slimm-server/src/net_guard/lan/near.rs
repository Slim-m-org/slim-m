// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the IPv6 networks this computer is on say about its router and its neighbours.
//!
//! A home gives every device a public IPv6 address next to its private one, and the router's
//! firewall keeps strangers away from it. This server stands behind that firewall, so a public
//! address in its own network is a device at home and not a place on the internet.

use std::net::{IpAddr, Ipv6Addr};

use super::{Cidr, OwnAddresses, RefusalLog, any_contains, settings};
use crate::net_guard::is_reserved;

/// The part of an address that names the device; networks with other sizes are rare enough at
/// home to be taken as this one.
const DEVICE_BITS: u32 = 64;

fn network(address: Ipv6Addr) -> u128 {
    u128::from(address) >> DEVICE_BITS << DEVICE_BITS
}

fn is_link_local(address: Ipv6Addr) -> bool {
    address.segments()[0] & 0xffc0 == 0xfe80
}

impl OwnAddresses {
    /// Adds what follows from the IPv6 addresses this computer holds and from its routers.
    ///
    /// Over IPv6 a router names itself by its link-local address, and it has the same device
    /// part, or the first one, in each network it gives out.
    pub(super) fn with_v6_networks(
        mut self,
        held: impl IntoIterator<Item = Ipv6Addr>,
        routers: impl IntoIterator<Item = Ipv6Addr>,
    ) -> Self {
        let routers = routers.into_iter().filter(|router| is_link_local(*router));
        let routers: Vec<u128> = routers
            .map(|router| u128::from(router) ^ network(router))
            .collect();
        for address in held {
            if address.is_loopback() || is_link_local(address) {
                continue;
            }
            let network = network(address);
            if !routers.is_empty() {
                let devices = routers.iter().copied().chain([0, 1]);
                let host = |device| Cidr::host(IpAddr::V6(Ipv6Addr::from(network | device)));
                self.denied.extend(devices.map(host));
            }
            if !is_reserved(IpAddr::V6(address)) {
                self.held_public.push(IpAddr::V6(address));
                self.links.push(Cidr {
                    network: IpAddr::V6(Ipv6Addr::from(network)),
                    prefix: (128 - DEVICE_BITS) as u8,
                });
            }
        }
        self
    }

    /// Whether `ip` is a public address in one of this computer's own networks.
    pub(super) fn is_next_door(&self, ip: IpAddr) -> bool {
        any_contains(&self.links, ip) && !any_contains(&self.public, ip)
    }
}

/// Whether one of `addresses` is next door to this computer as it is right now. Asks the system,
/// so it may take a moment.
pub(in crate::net_guard) fn any_next_door(addresses: &[IpAddr]) -> bool {
    static LOG: RefusalLog = RefusalLog::new();
    // IPv4 at home has private addresses only, so most requests need not ask the system.
    if !addresses.iter().any(IpAddr::is_ipv6) {
        return false;
    }
    let Some(own) = super::system::read() else {
        return false;
    };
    let own = own.with_settings(settings());
    let near = addresses.iter().find(|ip| own.is_next_door(**ip));
    if let Some(ip) = near {
        LOG.tell(
            *ip,
            "SLIMM_LINK_PREVIEW_ALLOW",
            "a link preview or a module without the Private network approval was kept from a \
             public address in this server's own network",
        );
    }
    near.is_some()
}

#[cfg(test)]
mod tests {
    use super::super::allowed_with_local_approval;
    use super::super::settings::{Settings, parse_list};
    use super::*;

    fn ip(text: &str) -> IpAddr {
        text.parse().unwrap()
    }

    /// A computer at home: a private and a public address, and a router that names itself fe80::.
    fn at_home() -> OwnAddresses {
        let held = [
            "::1",
            "fe80::5",
            "fd12:3456::5",
            "2606:4700:aaaa:bb00:1234::5",
        ];
        OwnAddresses::default()
            .with_denied(held.map(|held| Cidr::host(ip(held))))
            .with_v6_networks(
                held.map(|held| held.parse().unwrap()),
                ["fe80::9e3d:cfff:fe01:203".parse().unwrap()],
            )
    }

    #[test]
    fn a_router_known_by_its_link_local_address_is_refused_in_every_network() {
        for text in [
            "fd12:3456::9e3d:cfff:fe01:203",
            "fd12:3456::1",
            "fd12:3456::",
            "2606:4700:aaaa:bb00:9e3d:cfff:fe01:203",
            "2606:4700:aaaa:bb00::1",
        ] {
            assert!(!allowed_with_local_approval(ip(text), &at_home()), "{text}");
        }
        assert!(allowed_with_local_approval(ip("fd12:3456::77"), &at_home()));
    }

    #[test]
    fn a_neighbour_needs_the_local_approval_and_the_own_public_address_stays_reachable_with_it() {
        let (neighbour, own) = (
            ip("2606:4700:aaaa:bb00::77"),
            ip("2606:4700:aaaa:bb00:1234::5"),
        );
        assert!(at_home().is_next_door(neighbour) && at_home().is_next_door(own));
        assert!(allowed_with_local_approval(neighbour, &at_home()));
        assert!(allowed_with_local_approval(own, &at_home()));
        let elsewhere = ip("2606:4700:aaaa:bb01::77");
        assert!(!at_home().is_next_door(elsewhere));
        assert!(allowed_with_local_approval(elsewhere, &at_home()));
    }

    #[test]
    fn a_private_network_is_not_taken_for_the_internet() {
        assert!(!at_home().is_next_door(ip("fd12:3456::77")));
        assert!(!at_home().is_next_door(ip("fe80::77")));
    }

    fn list(raw: &str) -> Vec<Cidr> {
        parse_list("test", raw)
    }

    #[test]
    fn what_the_operator_allows_is_open_to_an_approved_module_and_stays_closed_to_previews() {
        let allowed = [
            "2606:4700:aaaa:bb00::1",
            "fd12:3456::1",
            "fd7a:115c:a1e0::53",
        ];
        let never = ["127.0.0.1", "169.254.169.254", "fe80::5", "fd00:ec2::254"];
        let settings = Settings {
            allowed: list(&[&allowed[..], &never[..]].concat().join(",")),
            denied: list(&allowed.join(",")),
            ..Settings::default()
        };
        let own = at_home().with_settings(&settings);
        for text in allowed {
            assert!(!allowed_with_local_approval(ip(text), &at_home()), "{text}");
            assert!(allowed_with_local_approval(ip(text), &own), "{text}");
        }
        for text in never {
            assert!(!allowed_with_local_approval(ip(text), &own), "{text}");
        }
        assert!(own.is_next_door(ip(allowed[0])));
    }

    #[test]
    fn what_link_previews_may_fetch_is_no_neighbour_to_anybody() {
        let settings = Settings {
            public: list("2606:4700:aaaa:bb00::1"),
            ..Settings::default()
        };
        let own = at_home().with_settings(&settings);
        assert!(!own.is_next_door(ip("2606:4700:aaaa:bb00::1")));
        assert!(own.is_next_door(ip("2606:4700:aaaa:bb00::2")));
        assert!(allowed_with_local_approval(
            ip("2606:4700:aaaa:bb00::1"),
            &own
        ));
    }

    #[test]
    fn the_operator_can_deny_the_own_public_address() {
        let held = "2606:4700:aaaa:bb00:1234::5";
        let settings = Settings {
            denied: list(held),
            ..Settings::default()
        };
        assert!(allowed_with_local_approval(ip(held), &at_home()));
        let own = at_home().with_settings(&settings);
        assert!(!allowed_with_local_approval(ip(held), &own));
    }
}
