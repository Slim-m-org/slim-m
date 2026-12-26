// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What Linux says about this computer's own addresses, routers and docker networks, read from
//! `/proc/net`.

use std::net::{IpAddr, Ipv4Addr};

use super::{Cidr, OwnAddresses, in_docker_range, v6};

/// The kernel's tables as text; a test hands in recorded ones.
struct Tables {
    fib_trie: String,
    route: String,
    if_inet6: String,
    ipv6_route: String,
}

#[cfg(target_os = "linux")]
pub(super) fn read() -> Option<OwnAddresses> {
    let must = |path| std::fs::read_to_string(path).ok();
    // A kernel without IPv6 has no such files, and then there is nothing of it to refuse.
    let may = |path| match std::fs::read_to_string(path) {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Some(String::new()),
        read => read.ok(),
    };
    let tables = Tables {
        fib_trie: must("/proc/net/fib_trie")?,
        route: must("/proc/net/route")?,
        if_inet6: may("/proc/net/if_inet6")?,
        ipv6_route: may("/proc/net/ipv6_route")?,
    };
    own_addresses(&tables, in_container())
}

/// `None` when the tables name no address at all, which no running computer's do.
fn own_addresses(tables: &Tables, in_container: bool) -> Option<OwnAddresses> {
    let mut found = parse_fib_trie(&tables.fib_trie);
    if found.is_empty() {
        return None;
    }
    found.extend(parse_default_gateways(&tables.route));
    let isolated = in_container && !sees_docker_interface(&tables.route, &tables.if_inet6);
    let own = OwnAddresses::new(found.into_iter().map(IpAddr::V4))
        .with_denied(bridge_networks(&tables.route, isolated))
        .with_denied(v6::own_ranges(
            &tables.if_inet6,
            &tables.ipv6_route,
            isolated,
        ))
        .with_v6_networks(
            v6::held(&tables.if_inet6),
            v6::default_routers(&tables.ipv6_route),
        );
    Some(own)
}

/// Whether this process runs in a container, where every directly connected network is a
/// docker network whatever its interface or address range.
#[cfg(target_os = "linux")]
fn in_container() -> bool {
    ["/.dockerenv", "/run/.containerenv"]
        .iter()
        .any(|path| std::path::Path::new(path).exists())
}

/// A container on host networking sees the host's docker bridges and its real LAN, so its
/// directly connected networks are not all docker networks.
fn sees_docker_interface(route_table: &str, if_inet6: &str) -> bool {
    let v4 = route_table
        .lines()
        .skip(1)
        .filter_map(|line| line.split_whitespace().next());
    let v6 = if_inet6
        .lines()
        .filter_map(|line| line.split_whitespace().nth(5));
    v4.chain(v6).any(is_docker_interface)
}

/// Directly connected routes that are docker networks: a `br-`/`docker` interface, any network
/// inside docker's 172.16/12 pool, or every direct network when `isolated` in a bridged container.
fn bridge_networks(route_table: &str, isolated: bool) -> Vec<Cidr> {
    route_table
        .lines()
        .skip(1)
        .filter_map(|line| {
            let mut cols = line.split_whitespace();
            let (iface, destination, gateway) = (cols.next()?, cols.next()?, cols.next()?);
            let mask = cols.nth(4)?;
            let network = Ipv4Addr::from(u32::from_str_radix(destination, 16).ok()?.swap_bytes());
            let prefix = u32::from_str_radix(mask, 16)
                .ok()?
                .swap_bytes()
                .count_ones();
            let direct = u32::from_str_radix(gateway, 16).ok()? == 0;
            let docker = is_docker_interface(iface);
            (direct && prefix > 0 && (docker || isolated || in_docker_range(network))).then_some(
                Cidr {
                    network: IpAddr::V4(network),
                    prefix: prefix as u8,
                },
            )
        })
        .collect()
}

/// The networks of containers and virtual machines, which exist only inside this computer.
pub(super) fn is_docker_interface(name: &str) -> bool {
    const STARTS: [&str; 11] = [
        "br-", "docker", "podman", "cni", "flannel", "virbr", "lxcbr", "lxdbr", "incusbr", "vmnet",
        "vboxnet",
    ];
    STARTS.iter().any(|start| name.starts_with(start))
}

fn parse_fib_trie(text: &str) -> Vec<Ipv4Addr> {
    let mut last: Option<Ipv4Addr> = None;
    let mut found = Vec::new();
    for line in text.lines() {
        let line = line.trim();
        if let Some(addr) = line.strip_prefix("|-- ") {
            last = addr.parse().ok();
        } else if line.starts_with("/32 host LOCAL")
            && let Some(addr) = last
        {
            found.push(addr);
        }
    }
    found
}

fn parse_default_gateways(text: &str) -> Vec<Ipv4Addr> {
    let gateway = |line: &str| {
        let mut cols = line.split_whitespace();
        let (_iface, destination, gateway) = (cols.next()?, cols.next()?, cols.next()?);
        if destination != "00000000" {
            return None;
        }
        let raw = u32::from_str_radix(gateway, 16).ok()?;
        Some(Ipv4Addr::from(raw.to_le_bytes()))
    };
    text.lines().skip(1).filter_map(gateway).collect()
}

#[cfg(test)]
mod tests {
    use super::super::allowed_with_local_approval;
    use super::*;

    fn ip(text: &str) -> IpAddr {
        text.parse().unwrap()
    }

    #[test]
    fn tables_that_name_no_address_are_not_taken_for_an_answer() {
        let tables = Tables {
            fib_trie: "Main:\n".to_owned(),
            route: String::new(),
            if_inet6: String::new(),
            ipv6_route: String::new(),
        };
        assert!(own_addresses(&tables, false).is_none());
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn this_computer_can_be_read() {
        assert!(read().is_some());
    }

    #[test]
    fn every_docker_bridge_network_in_the_route_table_is_refused() {
        let route = "Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\tMTU\tWindow\tIRTT\n\
            eth0\t00000000\t010011AC\t0003\t0\t0\t0\t00000000\t0\t0\t0\n\
            eth0\t000011AC\t00000000\t0001\t0\t0\t0\t0000FFFF\t0\t0\t0\n\
            br-ab12\t0002A8C0\t00000000\t0001\t0\t0\t0\t00FFFFFF\t0\t0\t0\n\
            eth1\t0000000A\t00000000\t0001\t0\t0\t0\t000000FF\t0\t0\t0\n\
            eth2\t000014AC\t00000000\t0001\t0\t0\t0\t0000FFFF\t0\t0\t0\n";
        let own = OwnAddresses::default().with_denied(bridge_networks(route, false));
        for text in ["172.17.0.9", "192.168.2.40", "172.20.3.4"] {
            assert!(!allowed_with_local_approval(ip(text), &own), "{text}");
        }
        assert!(allowed_with_local_approval(ip("10.5.5.5"), &own));
        assert!(allowed_with_local_approval(ip("192.168.1.5"), &own));
    }

    #[test]
    fn the_networks_of_virtual_machines_are_refused_and_a_bridge_to_the_lan_is_not() {
        let line = |name| format!("{name}\t007AA8C0\t00000000\t0001\t0\t0\t0\t00FFFFFF\t0\t0\t0\n");
        let refused = |name| {
            let route = format!("Iface\n{}", line(name));
            let own = OwnAddresses::default().with_denied(bridge_networks(&route, false));
            !allowed_with_local_approval(ip("192.168.122.9"), &own)
        };
        for name in [
            "virbr0", "podman1", "cni0", "lxdbr0", "lxcbr0", "incusbr0", "vmnet8", "vboxnet0",
        ] {
            assert!(refused(name), "{name}");
        }
        assert!(!refused("br0") && !refused("enp3s0"));
    }

    const BRIDGED_ROUTE: &str = "Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\tMTU\tWindow\tIRTT\n\
        eth0\t00000000\t0100590A\t0003\t0\t0\t0\t00000000\t0\t0\t0\n\
        eth0\t0000590A\t00000000\t0001\t0\t0\t0\t00FFFFFF\t0\t0\t0\n\
        eth0\t0030A8C0\t00000000\t0001\t0\t0\t0\t00F0FFFF\t0\t0\t0\n";

    #[test]
    fn a_bridged_containers_own_network_is_refused_whatever_its_range() {
        let own = OwnAddresses::default().with_denied(bridge_networks(BRIDGED_ROUTE, true));
        for text in ["10.89.0.7", "192.168.48.9", "192.168.63.250"] {
            assert!(!allowed_with_local_approval(ip(text), &own), "{text}");
        }
        for text in ["192.168.1.5", "10.5.5.5", "192.168.64.1"] {
            assert!(allowed_with_local_approval(ip(text), &own), "{text}");
        }
    }

    #[test]
    fn a_host_networked_container_keeps_its_lan_reachable() {
        let own = OwnAddresses::default().with_denied(bridge_networks(BRIDGED_ROUTE, false));
        assert!(allowed_with_local_approval(ip("10.89.0.7"), &own));
        assert!(allowed_with_local_approval(ip("192.168.48.9"), &own));
    }

    #[test]
    fn docker_interfaces_mark_a_host_networked_container() {
        let host = "Iface\tDestination\nenp3s0\t0000A8C0\ndocker0\t000011AC\n";
        assert!(sees_docker_interface(host, ""));
        assert!(sees_docker_interface("", "fd00 02 40 00 80 br-ab12\n"));
        assert!(!sees_docker_interface(
            BRIDGED_ROUTE,
            "fd00 02 40 00 80 eth0\n"
        ));
    }

    #[test]
    fn the_fib_trie_yields_only_local_host_entries() {
        let trie = "Main:\n  +-- 0.0.0.0/0 3 0 5\n     |-- 0.0.0.0\n        /0 universe UNICAST\n     +-- 10.0.0.0/24 2 0 2\n        |-- 10.0.0.0\n           /32 link BROADCAST\n           /24 link UNICAST\n        |-- 10.0.0.5\n           /32 host LOCAL\n";
        assert_eq!(parse_fib_trie(trie), vec![Ipv4Addr::new(10, 0, 0, 5)]);
    }

    #[test]
    fn every_default_route_yields_its_gateway() {
        let route = "Iface\tDestination\tGateway\tFlags\neth0\t00000000\t010011AC\t0003\neth1\t00000000\t0101A8C0\t0003\neth0\t0000FEA9\t00000000\t0001\n";
        assert_eq!(
            parse_default_gateways(route),
            [Ipv4Addr::new(172, 17, 0, 1), Ipv4Addr::new(192, 168, 1, 1)]
        );
    }
}
