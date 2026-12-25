// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whether a caller's address is on a network the operator owns.

use std::net::IpAddr;

use super::lan::{is_lan, is_tailnet, unmapped};

/// Whether `ip` is an address a client reaches this server from on a network the operator
/// owns: loopback, the LAN ranges, link-local (v4 and v6), ULA (Tailscale's included) and CGNAT (100.64.0.0/10).
pub fn is_local_network(ip: IpAddr) -> bool {
    let ip = unmapped(ip);
    if ip.is_loopback() || is_lan(ip) {
        return true;
    }
    match ip {
        IpAddr::V4(v4) => {
            let [a, b, ..] = v4.octets();
            v4.is_link_local() || (a == 100 && (64..128).contains(&b))
        }
        IpAddr::V6(v6) => (v6.segments()[0] & 0xffc0) == 0xfe80 || is_tailnet(v6),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ip(text: &str) -> IpAddr {
        text.parse().unwrap()
    }

    #[test]
    fn covers_lan_link_local_ula_and_cgnat() {
        for local in [
            "127.0.0.1",
            "::1",
            "10.1.2.3",
            "192.168.1.9",
            "172.20.0.4",
            "169.254.1.1",
            "fe80::1",
            "fd00::7",
            "fd7a:115c:a1e0::53",
            "100.64.0.1",
            "100.127.255.254",
            "::ffff:192.168.1.9",
        ] {
            assert!(is_local_network(ip(local)), "{local}");
        }
        for public in [
            "8.8.8.8",
            "100.63.255.255",
            "100.128.0.1",
            "172.32.0.1",
            "2001:db8::1",
        ] {
            assert!(!is_local_network(ip(public)), "{public}");
        }
    }
}
