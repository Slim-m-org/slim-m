// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What Windows and macOS say about this computer's network, in one form for both.

use std::net::IpAddr;

use super::{Cidr, OwnAddresses, unmapped};

/// One address this computer holds.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct Held {
    /// The name a person sees for the interface.
    pub interface: String,
    pub address: IpAddr,
    pub prefix: u8,
}

/// `None` when the system named no address at all, which no running computer does.
pub(super) fn own_addresses(held: &[Held], routers: &[IpAddr]) -> Option<OwnAddresses> {
    if held.is_empty() {
        return None;
    }
    let own = held.iter().map(|held| held.address);
    let virtual_networks = held
        .iter()
        .filter(|held| is_virtual(&held.interface) && held.prefix > 0)
        .filter_map(|held| Cidr::parse(&format!("{}/{}", unmapped(held.address), held.prefix)));
    let v6 = |ip: &IpAddr| match ip {
        IpAddr::V6(v6) => Some(*v6),
        IpAddr::V4(_) => None,
    };
    let known = OwnAddresses::new(own.chain(routers.iter().copied()))
        .with_denied(virtual_networks)
        .with_v6_networks(
            held.iter().filter_map(|held| v6(&held.address)),
            routers.iter().filter_map(v6),
        );
    Some(known)
}

/// A network that exists only inside this computer: the switches of WSL, Hyper-V, VMware and
/// VirtualBox on Windows, the bridges of virtual machines and of internet sharing on macOS. An
/// external Hyper-V switch is the way to the real network, so its name is not among them.
fn is_virtual(interface: &str) -> bool {
    const STARTS: [&str; 8] = [
        "vEthernet (WSL",
        "vEthernet (Default Switch",
        "vEthernet (nat",
        "VMware Network Adapter",
        "VirtualBox Host-Only",
        "bridge",
        "vmnet",
        "vboxnet",
    ];
    STARTS.iter().any(|start| interface.starts_with(start))
}

#[cfg(test)]
mod tests {
    use super::super::allowed_with_local_approval;
    use super::*;

    fn ip(text: &str) -> IpAddr {
        text.parse().unwrap()
    }

    fn held(lines: &str) -> Vec<Held> {
        lines
            .lines()
            .map(|line| {
                let mut parts = line.split('|').map(str::trim);
                Held {
                    interface: parts.next().unwrap().to_owned(),
                    address: ip(parts.next().unwrap()),
                    prefix: parts.next().unwrap().parse().unwrap(),
                }
            })
            .collect()
    }

    /// The layout of a Windows 11 computer with WSL.
    const WINDOWS: &str = "Wi-Fi | 192.168.178.34 | 24
Wi-Fi | fd00:1234:5678::a1b2 | 64
Wi-Fi | fe80::9d1c:22ff:fe01:1 | 64
vEthernet (WSL (Hyper-V firewall)) | 172.29.80.1 | 20
vEthernet (Default Switch) | 192.168.96.1 | 20
Loopback Pseudo-Interface 1 | 127.0.0.1 | 8
Loopback Pseudo-Interface 1 | ::1 | 128";

    /// The layout of a Mac that runs a virtual machine.
    const MAC: &str = "lo0 | 127.0.0.1 | 8
en0 | 10.0.1.23 | 24
en0 | fd4e:1::23 | 64
bridge100 | 192.168.64.1 | 24";

    fn check(own: &OwnAddresses, refused: &[&str], allowed: &[&str]) {
        for text in refused {
            assert!(!allowed_with_local_approval(ip(text), own), "{text}");
        }
        for text in allowed {
            assert!(allowed_with_local_approval(ip(text), own), "{text}");
        }
    }

    #[test]
    fn on_windows_the_computer_its_router_and_its_virtual_networks_are_refused() {
        let routers = [ip("192.168.178.1"), ip("fd00:1234:5678::1")];
        let own = own_addresses(&held(WINDOWS), &routers).unwrap();
        check(
            &own,
            &[
                "192.168.178.34",
                "192.168.178.1",
                "fd00:1234:5678::1",
                "fd00:1234:5678::a1b2",
                "172.29.85.9",
                "192.168.100.7",
                "127.0.0.1",
            ],
            &["192.168.178.40", "fd00:1234:5678::40"],
        );
    }

    #[test]
    fn on_windows_other_virtual_networks_are_refused_and_an_external_switch_is_not() {
        let held = held(
            "vEthernet (nat) | 172.30.0.1 | 20
VMware Network Adapter VMnet8 | 192.168.80.1 | 24
VirtualBox Host-Only Network | 192.168.56.1 | 24
vEthernet (External) | 192.168.178.34 | 24
vEthernet (External) | 2606:4700:aaaa:bb00::a1b2 | 64",
        );
        let own = own_addresses(&held, &[ip("fe80::1:2")]).unwrap();
        check(
            &own,
            &[
                "172.30.1.9",
                "192.168.80.128",
                "192.168.56.101",
                "2606:4700:aaaa:bb00::1:2",
            ],
            &["192.168.178.40", "2606:4700:aaaa:bb00::77"],
        );
    }

    #[test]
    fn on_a_mac_the_computer_its_router_and_its_virtual_networks_are_refused() {
        let own = own_addresses(&held(MAC), &[ip("10.0.1.1")]).unwrap();
        check(
            &own,
            &["10.0.1.23", "10.0.1.1", "192.168.64.5", "fd4e:1::23"],
            &["10.0.1.24", "fd4e:1::24", "192.168.65.5"],
        );
    }

    #[test]
    fn a_system_that_names_no_address_has_not_answered() {
        assert!(own_addresses(&[], &[ip("10.0.1.1")]).is_none());
    }
}
