// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! macOS's route table as its `sysctl` writes it: messages of a fixed head and, for each bit of
//! `rtm_addrs`, a socket address filled up to four bytes. Read by hand so that it is tested on
//! every system.

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

/// `sizeof(struct rt_msghdr)`.
const HEAD: usize = 92;
const VERSION: u8 = 5;
const VERSION_AT: usize = 2;
const ADDRS_AT: usize = 12;
const DESTINATION: u32 = 1;
const GATEWAY: u32 = 2;
const INET: u8 = 2;
const INET6: u8 = 30;

#[cfg(target_vendor = "apple")]
const _: () = {
    assert!(HEAD == size_of::<libc::rt_msghdr>());
    assert!(ADDRS_AT == std::mem::offset_of!(libc::rt_msghdr, rtm_addrs));
    assert!(VERSION as i32 == libc::RTM_VERSION);
    assert!(INET as i32 == libc::AF_INET && INET6 as i32 == libc::AF_INET6);
};

/// The routers of all default routes; `None` when the table is not in the form known here.
pub(super) fn default_routers(mut table: &[u8]) -> Option<Vec<IpAddr>> {
    let mut routers = Vec::new();
    while !table.is_empty() {
        let length = usize::from(u16::from_ne_bytes([*table.first()?, *table.get(1)?]));
        if length < HEAD || *table.get(VERSION_AT)? != VERSION {
            return None;
        }
        let message = table.get(..length)?;
        let present = u32::from_ne_bytes(message[ADDRS_AT..ADDRS_AT + 4].try_into().ok()?);
        if present & DESTINATION != 0 && present & GATEWAY != 0 {
            let (destination, rest) = socket_address(&message[HEAD..])?;
            let (router, _) = socket_address(rest)?;
            if destination.is_some_and(|to| to.is_unspecified()) {
                routers.extend(router);
            }
        }
        table = &table[length..];
    }
    Some(routers)
}

/// The first socket address, `None` inside when it is no IP address, and what follows it.
fn socket_address(from: &[u8]) -> Option<(Option<IpAddr>, &[u8])> {
    let length = usize::from(*from.first()?);
    let filled = length.max(1).next_multiple_of(4);
    let address = from.get(..filled)?;
    let ip = match *address.get(1)? {
        // A destination may be cut short after its last byte that is not zero.
        INET => Some(IpAddr::V4(Ipv4Addr::from(padded::<4>(
            &address[..length],
            4,
        )))),
        INET6 => Some(IpAddr::V6(Ipv6Addr::from(padded::<16>(
            &address[..length],
            8,
        )))),
        _ => None,
    };
    Some((ip, &from[filled..]))
}

fn padded<const N: usize>(address: &[u8], start: usize) -> [u8; N] {
    let mut bytes = [0; N];
    for (byte, given) in bytes.iter_mut().zip(address.iter().skip(start)) {
        *byte = *given;
    }
    bytes
}

#[cfg(test)]
mod tests {
    use super::*;

    fn v4(address: [u8; 4]) -> Vec<u8> {
        let mut bytes = vec![16, INET, 0, 0];
        bytes.extend(address);
        bytes.resize(16, 0);
        bytes
    }

    fn v6(address: &str) -> Vec<u8> {
        let mut bytes = vec![28, INET6, 0, 0, 0, 0, 0, 0];
        bytes.extend(address.parse::<Ipv6Addr>().unwrap().octets());
        bytes.resize(28, 0);
        bytes
    }

    fn message(present: u32, addresses: &[Vec<u8>]) -> Vec<u8> {
        let mut bytes = vec![0; HEAD];
        bytes[VERSION_AT] = VERSION;
        bytes[ADDRS_AT..ADDRS_AT + 4].copy_from_slice(&present.to_ne_bytes());
        bytes.extend(addresses.concat());
        let length = u16::try_from(bytes.len()).unwrap();
        bytes[..2].copy_from_slice(&length.to_ne_bytes());
        bytes
    }

    fn table() -> Vec<u8> {
        let empty_mask = vec![0, 0, 0, 0];
        // sdl_len 20: a router that is an interface, not an address.
        let mut link = vec![20, 18, 4, 0];
        link.resize(20, 0);
        [
            message(7, &[v4([0; 4]), v4([192, 168, 1, 1]), empty_mask.clone()]),
            message(
                7,
                &[
                    v4([10, 8, 0, 0]),
                    v4([192, 168, 1, 9]),
                    vec![5, 0, 0, 0, 255, 0, 0, 0],
                ],
            ),
            message(7, &[v6("::"), v6("fd00::1"), empty_mask.clone()]),
            message(7, &[v4([0; 4]), link, empty_mask]),
        ]
        .concat()
    }

    #[test]
    fn the_routers_of_default_routes_are_found_and_no_others() {
        let routers = default_routers(&table()).unwrap();
        let expected: [IpAddr; 2] = [[192, 168, 1, 1].into(), "fd00::1".parse().unwrap()];
        assert_eq!(routers, expected);
    }

    #[test]
    fn a_table_cut_short_anywhere_never_panics_and_is_never_half_an_answer() {
        let table = table();
        let ends: Vec<usize> = (1..table.len())
            .filter(|end| default_routers(&table[..*end]).is_some())
            .collect();
        // Only a cut between two messages is still a whole table.
        assert_eq!(ends.len(), 3);
    }

    #[test]
    fn another_version_or_a_length_of_nothing_is_no_answer() {
        let mut other = table();
        other[VERSION_AT] = 6;
        assert!(default_routers(&other).is_none());
        assert!(default_routers(&[0; 200]).is_none());
        assert_eq!(default_routers(&[]), Some(Vec::new()));
    }
}
