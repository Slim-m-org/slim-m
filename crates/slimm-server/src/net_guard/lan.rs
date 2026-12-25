// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The one thing a module's local network approval lifts: private LAN
//! ranges (10/8, 172.16/12, 192.168/16, fc00::/7). Loopback, link-local, the
//! cloud metadata address and everything else [`super::is_blocked`] refuses
//! stay refused, and so do the server's own addresses, its docker host, every
//! docker bridge network it can see and the operator's deny list, which are
//! private ranges too but are not "a device at home".
//!
//! The operator can name addresses in `SLIMM_OUTBOUND_ALLOW` that are open to an approved module
//! even where they would count as this server's. It opens nothing to link previews, which any
//! member can ask for: `SLIMM_LINK_PREVIEW_ALLOW` does that, for public addresses only. Nothing
//! else reserved is lifted.

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::sync::atomic::{AtomicBool, Ordering};

use reqwest::dns::{Addrs, Name, Resolve, Resolving};
use tokio::net::lookup_host;

use super::is_reserved;

#[cfg(any(target_vendor = "apple", test))]
mod apple_routes;
#[cfg(any(windows, target_vendor = "apple", test))]
mod interfaces;
#[cfg(any(target_os = "linux", test))]
mod linux;
mod near;
mod refusal_log;
mod settings;
#[cfg(any(target_os = "linux", test))]
mod v6;

#[cfg(target_vendor = "apple")]
#[path = "lan/apple.rs"]
mod system;
#[cfg(target_os = "linux")]
use linux as system;
#[cfg(windows)]
#[path = "lan/windows.rs"]
mod system;
/// Any other system: nothing is known, so no private address is let through.
#[cfg(not(any(target_os = "linux", windows, target_vendor = "apple")))]
mod system {
    pub(super) fn read() -> Option<super::OwnAddresses> {
        None
    }
}

pub(super) use near::any_next_door;
use refusal_log::RefusalLog;
use settings::{can_be_opened, is_cloud_metadata, settings};

/// Lets an integration test dial the loopback listener a fake upstream binds to.
static LOOPBACK_AS_LAN_FOR_TESTS: AtomicBool = AtomicBool::new(false);

/// Test seam only: no production path calls it.
#[doc(hidden)]
pub fn treat_loopback_as_lan_for_tests(on: bool) {
    LOOPBACK_AS_LAN_FOR_TESTS.store(on, Ordering::SeqCst);
}

/// An address or a CIDR range, v4 or v6.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Cidr {
    network: IpAddr,
    prefix: u8,
}

impl Cidr {
    fn host(ip: IpAddr) -> Self {
        let prefix = if ip.is_ipv4() { 32 } else { 128 };
        Self {
            network: ip,
            prefix,
        }
    }

    /// `10.0.0.5` or `10.0.0.0/24`; `None` for anything else. A mapped IPv4 range may count its
    /// prefix in either family, `::ffff:10.0.0.0/120` or `/24`.
    pub fn parse(text: &str) -> Option<Self> {
        let (addr, prefix) = match text.split_once('/') {
            Some((addr, prefix)) => (addr, Some(prefix.parse::<u8>().ok()?)),
            None => (text, None),
        };
        let written: IpAddr = addr.trim().parse().ok()?;
        let network = unmapped(written);
        let max = if network.is_ipv4() { 32 } else { 128 };
        let prefix = match prefix {
            Some(prefix) if written != network && prefix >= 96 => prefix - 96,
            prefix => prefix.unwrap_or(max),
        };
        (prefix <= max).then_some(Self { network, prefix })
    }

    /// Whether the address it was written with is the first one in the range.
    fn starts_at_its_network(&self) -> bool {
        let (address, bits) = match self.network {
            IpAddr::V4(v4) => (u128::from(u32::from(v4)), 32),
            IpAddr::V6(v6) => (u128::from(v6), 128),
        };
        address.trailing_zeros().min(bits) >= bits - u32::from(self.prefix)
    }

    pub fn contains(&self, ip: IpAddr) -> bool {
        let (net, ip) = match (self.network, unmapped(ip)) {
            (IpAddr::V4(n), IpAddr::V4(i)) => (u128::from(u32::from(n)), u128::from(u32::from(i))),
            (IpAddr::V6(n), IpAddr::V6(i)) => (u128::from(n), u128::from(i)),
            _ => return false,
        };
        let bits = if self.network.is_ipv4() { 32 } else { 128 };
        let shift = bits - u32::from(self.prefix);
        shift >= 128 || (net >> shift) == (ip >> shift)
    }
}

/// Reads the operator's settings about outbound addresses, which reports mistakes in them.
pub fn check_settings() {
    settings();
}

/// Addresses and networks that are the server itself, its host or its container networks,
/// which a private range would otherwise admit.
#[derive(Debug, Default, Clone)]
pub struct OwnAddresses {
    denied: Vec<Cidr>,
    /// The networks in which a public address is a neighbour; see [`near`].
    links: Vec<Cidr>,
    /// The public addresses this computer holds itself.
    held_public: Vec<IpAddr>,
    /// `SLIMM_MODULE_LAN_DENY`, which is in `denied` too.
    denied_by_operator: Vec<Cidr>,
    /// What the operator named in `SLIMM_OUTBOUND_ALLOW`.
    allowed: Vec<Cidr>,
    /// What the operator named in `SLIMM_LINK_PREVIEW_ALLOW`.
    public: Vec<Cidr>,
}

impl OwnAddresses {
    pub fn new(addresses: impl IntoIterator<Item = IpAddr>) -> Self {
        let mut denied = Vec::new();
        for ip in addresses {
            denied.push(Cidr::host(unmapped(ip)));
            if let IpAddr::V4(v4) = ip
                && in_docker_range(v4)
            {
                let [a, b, ..] = v4.octets();
                denied.push(Cidr {
                    network: IpAddr::V4(Ipv4Addr::new(a, b, 0, 0)),
                    prefix: 16,
                });
            }
        }
        Self {
            denied,
            ..Self::default()
        }
    }

    /// Adds operator-chosen hosts and networks that stay refused.
    pub fn with_denied(mut self, extra: impl IntoIterator<Item = Cidr>) -> Self {
        self.denied.extend(extra);
        self
    }

    fn with_settings(mut self, settings: &settings::Settings) -> Self {
        self.allowed.extend(&settings.allowed);
        self.public.extend(&settings.public);
        self.denied
            .extend(settings.denied.iter().chain(&settings.host));
        self.denied_by_operator.extend(&settings.denied);
        self
    }

    /// What this host answers on right now with its routers and its docker networks, the
    /// `SLIMM_DIRECT_ADDRESSES` hosts and the `SLIMM_MODULE_LAN_DENY` list. Every private
    /// address when the system does not say.
    pub fn detect() -> Self {
        system::read()
            .unwrap_or_else(Self::unknown)
            .with_settings(settings())
    }

    /// Nobody knows which private addresses are the server's own, so all of them may be.
    fn unknown() -> Self {
        static SAID: std::sync::Once = std::sync::Once::new();
        SAID.call_once(|| {
            tracing::warn!(
                "this computer's own addresses and routers cannot be read; modules stay out of \
                 the local network except for what SLIMM_OUTBOUND_ALLOW names"
            );
        });
        let everything = [
            IpAddr::V4(Ipv4Addr::UNSPECIFIED),
            IpAddr::V6(Ipv6Addr::UNSPECIFIED),
        ];
        Self::default().with_denied(everything.map(|network| Cidr { network, prefix: 0 }))
    }

    fn covers(&self, ip: IpAddr) -> bool {
        any_contains(&self.denied, ip)
    }
}

fn any_contains(ranges: &[Cidr], ip: IpAddr) -> bool {
    ranges.iter().any(|cidr| cidr.contains(ip))
}

/// Docker's default bridge networks live in 172.16/12.
fn in_docker_range(ip: Ipv4Addr) -> bool {
    let [a, b, ..] = ip.octets();
    a == 172 && (16..32).contains(&b)
}

pub(super) fn is_lan(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => is_lan_v4(v4),
        IpAddr::V6(v6) => match v6.to_ipv4_mapped() {
            Some(v4) => is_lan_v4(v4),
            None => (v6.segments()[0] & 0xfe00) == 0xfc00 && !is_tailnet(v6),
        },
    }
}

/// Tailscale's own range, refused like the 100.64/10 it uses for IPv4: those are other people's
/// and other places' computers, not devices at home.
pub(super) fn is_tailnet(ip: Ipv6Addr) -> bool {
    ip.segments()[..3] == [0xfd7a, 0x115c, 0xa1e0]
}

fn is_lan_v4(ip: Ipv4Addr) -> bool {
    let [a, b, ..] = ip.octets();
    a == 10 || in_docker_range(ip) || (a == 192 && b == 168)
}

pub(super) fn unmapped(ip: IpAddr) -> IpAddr {
    match ip {
        IpAddr::V6(v6) => v6.to_ipv4_mapped().map_or(ip, IpAddr::V4),
        IpAddr::V4(_) => ip,
    }
}

/// Whether a module holding the local network approval may dial `ip`: a public address, this
/// server's own included unless the operator denied it, or a private LAN address that is not
/// this server's own.
pub fn allowed_with_local_approval(ip: IpAddr, own: &OwnAddresses) -> bool {
    if LOOPBACK_AS_LAN_FOR_TESTS.load(Ordering::SeqCst) && ip.is_loopback() {
        return true;
    }
    if is_cloud_metadata(ip) {
        return false;
    }
    if any_contains(&own.allowed, ip) && can_be_opened(ip) {
        return true;
    }
    let near = own.is_next_door(ip);
    let held = own.held_public.contains(&ip) && !any_contains(&own.denied_by_operator, ip);
    if !is_reserved(ip) && (!near || held) {
        return true;
    }
    (near || is_lan(ip)) && !own.covers(unmapped(ip))
}

/// Whether a module holding the local network approval may dial all of `addresses` right now.
/// Asks the system, so it may take a moment.
pub fn all_allowed_with_local_approval(addresses: &[IpAddr]) -> bool {
    static LOG: RefusalLog = RefusalLog::new();
    let own = OwnAddresses::detect();
    let refused = |ip: &&IpAddr| !allowed_with_local_approval(**ip, &own);
    let Some(ip) = addresses.iter().find(refused) else {
        return true;
    };
    if can_be_opened(*ip) {
        LOG.tell(
            *ip,
            "SLIMM_OUTBOUND_ALLOW",
            "a module was kept from an address that counts as this server's own or is denied",
        );
    }
    false
}

/// As [`super::GuardResolver`], but lifting only the private LAN ranges.
pub struct LanGuardResolver;

impl Resolve for LanGuardResolver {
    fn resolve(&self, name: Name) -> Resolving {
        Box::pin(async move {
            let host = name.as_str().to_owned();
            let resolved: Vec<SocketAddr> = lookup_host((host.as_str(), 0))
                .await
                .map_err(|err| -> Box<dyn std::error::Error + Send + Sync> { Box::new(err) })?
                .collect();
            let ips: Vec<IpAddr> = resolved.iter().map(SocketAddr::ip).collect();
            let allowed =
                tokio::task::spawn_blocking(move || all_allowed_with_local_approval(&ips)).await?;
            if resolved.is_empty() || !allowed {
                return Err("blocked address refused".into());
            }
            Ok(Box::new(resolved.into_iter()) as Addrs)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::settings::{direct_hosts, parse_list};
    use super::*;

    fn ip(text: &str) -> IpAddr {
        text.parse().unwrap()
    }

    fn own() -> OwnAddresses {
        OwnAddresses::new([ip("192.168.1.2"), ip("172.17.0.2")])
    }

    #[test]
    fn local_approval_admits_private_lan_addresses() {
        for text in [
            "192.168.1.10",
            "10.0.0.5",
            "172.20.1.1",
            "fd12::5",
            "::ffff:10.0.0.5",
        ] {
            assert!(allowed_with_local_approval(ip(text), &own()), "{text}");
        }
    }

    #[test]
    fn local_approval_never_admits_loopback_link_local_or_metadata() {
        for text in [
            "127.0.0.1",
            "::1",
            "169.254.169.254",
            "169.254.1.1",
            "fe80::1",
            "0.0.0.0",
            "100.64.0.1",
            "::ffff:127.0.0.1",
            "fd7a:115c:a1e0::53",
        ] {
            assert!(!allowed_with_local_approval(ip(text), &own()), "{text}");
        }
    }

    #[test]
    fn local_approval_refuses_the_servers_own_addresses_and_docker_bridge() {
        for text in [
            "192.168.1.2",
            "172.17.0.2",
            "172.17.0.1",
            "172.17.5.9",
            "::ffff:192.168.1.2",
        ] {
            assert!(!allowed_with_local_approval(ip(text), &own()), "{text}");
        }
        assert!(allowed_with_local_approval(ip("192.168.1.3"), &own()));
    }

    #[test]
    fn the_docker_hosts_direct_address_and_operator_deny_list_stay_refused() {
        let own = OwnAddresses::new([ip("172.17.0.2")])
            .with_denied(
                direct_hosts("10.0.0.100:443, [fd00::7]:443, example.com:443")
                    .into_iter()
                    .map(Cidr::host),
            )
            .with_denied(parse_list(
                "test",
                "192.168.1.0/24, 10.9.9.9, nonsense, 10.1.0.0/99",
            ));
        for text in [
            "10.0.0.100",
            "fd00::7",
            "192.168.1.77",
            "10.9.9.9",
            "::ffff:10.0.0.100",
        ] {
            assert!(!allowed_with_local_approval(ip(text), &own), "{text}");
        }
        for text in ["10.0.0.101", "192.168.2.5", "10.1.0.1"] {
            assert!(allowed_with_local_approval(ip(text), &own), "{text}");
        }
    }

    #[test]
    fn the_configured_docker_host_address_stays_refused() {
        let own = OwnAddresses::default().with_denied(parse_list("test", "192.168.1.50, fd00::50"));
        for text in ["192.168.1.50", "fd00::50"] {
            assert!(!allowed_with_local_approval(ip(text), &own), "{text}");
        }
        assert!(allowed_with_local_approval(ip("192.168.1.51"), &own));
    }

    #[test]
    fn local_approval_still_admits_public_addresses() {
        assert!(allowed_with_local_approval(ip("1.1.1.1"), &own()));
    }

    #[test]
    fn no_private_address_is_let_through_while_the_own_ones_are_unknown() {
        let own = OwnAddresses::unknown();
        for text in ["192.168.1.1", "10.0.0.5", "172.20.0.1", "fd12::5"] {
            assert!(!allowed_with_local_approval(ip(text), &own), "{text}");
        }
        assert!(allowed_with_local_approval(ip("1.1.1.1"), &own));
    }

    #[tokio::test]
    async fn the_lan_resolver_refuses_a_name_that_resolves_to_loopback() {
        let refused = LanGuardResolver.resolve("localhost".parse().unwrap()).await;
        assert!(refused.is_err());
    }

    #[test]
    fn local_approval_never_admits_a_metadata_service_in_the_private_range() {
        for text in ["fd00:ec2::254", "fd00:ec2::23", "fd20:ce::254"] {
            assert!(!allowed_with_local_approval(ip(text), &own()), "{text}");
        }
    }

    #[test]
    fn a_mapped_range_counts_its_prefix_in_either_family() {
        for text in ["::ffff:10.0.0.0/104", "::ffff:10.0.0.0/8"] {
            let range = Cidr::parse(text).unwrap();
            assert!(range.contains(ip("10.9.9.9")), "{text}");
            assert!(!range.contains(ip("11.0.0.1")), "{text}");
        }
        assert!(Cidr::parse("::ffff:10.0.0.0/64").is_none());
    }
}
