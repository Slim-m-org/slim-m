// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What macOS says about this computer's own addresses and routers.

use std::ffi::CStr;
use std::net::IpAddr;
use std::ptr::{null_mut, read_unaligned};

use super::OwnAddresses;
use super::apple_routes::default_routers;
use super::interfaces::{Held, own_addresses};

pub(super) fn read() -> Option<OwnAddresses> {
    own_addresses(&held()?, &default_routers(&route_table()?)?)
}

fn held() -> Option<Vec<Held>> {
    let mut first: *mut libc::ifaddrs = null_mut();
    // SAFETY: the list is only read below, before it is given back.
    if unsafe { libc::getifaddrs(&raw mut first) } != 0 {
        return None;
    }
    let mut held = Vec::new();
    let mut next = first;
    // SAFETY: a list that ends in null; its names are C strings.
    while let Some(entry) = unsafe { next.as_ref() } {
        if let Some(address) = unsafe { address(entry.ifa_addr) } {
            let mask = unsafe { mask_bits(entry.ifa_netmask, address.is_ipv4()) };
            held.push(Held {
                interface: unsafe { CStr::from_ptr(entry.ifa_name) }
                    .to_string_lossy()
                    .into_owned(),
                address,
                prefix: mask.unwrap_or(if address.is_ipv4() { 32 } else { 128 }),
            });
        }
        next = entry.ifa_next;
    }
    // SAFETY: the list from above, given back once.
    unsafe { libc::freeifaddrs(first) };
    Some(held)
}

/// # Safety
/// `from` must point at a socket address or be null.
unsafe fn address(from: *const libc::sockaddr) -> Option<IpAddr> {
    // SAFETY: the family says which of the two forms the address has.
    unsafe {
        match i32::from(from.as_ref()?.sa_family) {
            libc::AF_INET => {
                let v4 = read_unaligned(from.cast::<libc::sockaddr_in>());
                Some(IpAddr::from(v4.sin_addr.s_addr.to_ne_bytes()))
            }
            libc::AF_INET6 => {
                let v6 = read_unaligned(from.cast::<libc::sockaddr_in6>());
                Some(IpAddr::from(v6.sin6_addr.s6_addr))
            }
            _ => None,
        }
    }
}

/// The length of a netmask, whose own family field the system does not always fill in.
///
/// # Safety
/// `mask` must point at a netmask of an address of that family, or be null.
unsafe fn mask_bits(mask: *const libc::sockaddr, v4: bool) -> Option<u8> {
    if mask.is_null() {
        return None;
    }
    // SAFETY: getifaddrs hands out netmasks in the full size of their family.
    let ones = unsafe {
        if v4 {
            let mask = read_unaligned(mask.cast::<libc::sockaddr_in>());
            mask.sin_addr.s_addr.count_ones()
        } else {
            let mask = read_unaligned(mask.cast::<libc::sockaddr_in6>());
            u128::from_ne_bytes(mask.sin6_addr.s6_addr).count_ones()
        }
    };
    u8::try_from(ones).ok()
}

/// Every route that leads through a router, as the kernel writes them.
fn route_table() -> Option<Vec<u8>> {
    let mut name = [
        libc::CTL_NET,
        libc::PF_ROUTE,
        0,
        libc::AF_UNSPEC,
        libc::NET_RT_FLAGS,
        libc::RTF_GATEWAY,
    ];
    // The table can grow between the question for its size and the one for itself.
    for _ in 0..4 {
        let mut size = 0;
        // SAFETY: asks only for the size.
        let asked = unsafe {
            libc::sysctl(
                name.as_mut_ptr(),
                name.len() as u32,
                null_mut(),
                &raw mut size,
                null_mut(),
                0,
            )
        };
        if asked != 0 {
            return None;
        }
        size += 4096;
        let mut table = vec![0u8; size];
        // SAFETY: `size` is the length of the buffer.
        let read = unsafe {
            libc::sysctl(
                name.as_mut_ptr(),
                name.len() as u32,
                table.as_mut_ptr().cast(),
                &raw mut size,
                null_mut(),
                0,
            )
        };
        if read == 0 {
            table.truncate(size);
            return Some(table);
        }
    }
    None
}

#[cfg(test)]
mod tests {
    #[test]
    fn this_computer_can_be_read() {
        let own = super::read().expect("this computer has addresses");
        println!("refused here: {own:?}");
    }
}
