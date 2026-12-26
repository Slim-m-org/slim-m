// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What Windows says about this computer's own addresses and routers.

use std::net::IpAddr;
use std::ptr::null;

use windows_sys::Win32::Foundation::{ERROR_BUFFER_OVERFLOW, NO_ERROR};
use windows_sys::Win32::NetworkManagement::IpHelper::{
    GAA_FLAG_INCLUDE_GATEWAYS, GAA_FLAG_SKIP_ANYCAST, GAA_FLAG_SKIP_DNS_SERVER,
    GAA_FLAG_SKIP_MULTICAST, GetAdaptersAddresses, IP_ADAPTER_ADDRESSES_LH,
};
use windows_sys::Win32::Networking::WinSock::{
    AF_INET, AF_INET6, AF_UNSPEC, SOCKADDR_IN, SOCKADDR_IN6, SOCKET_ADDRESS,
};

use super::OwnAddresses;
use super::interfaces::{Held, own_addresses};

pub(super) fn read() -> Option<OwnAddresses> {
    let buffer = adapters()?;
    let (mut held, mut routers) = (Vec::new(), Vec::new());
    let mut next = buffer.as_ptr().cast::<IP_ADAPTER_ADDRESSES_LH>();
    // SAFETY: Windows filled the buffer with lists that end in null and point only into it.
    while let Some(adapter) = unsafe { next.as_ref() } {
        // SAFETY: a string that ends in a zero, inside the same buffer.
        let interface = unsafe { text(adapter.FriendlyName) };
        let mut unicast = adapter.FirstUnicastAddress;
        // SAFETY: as for the adapters.
        while let Some(entry) = unsafe { unicast.as_ref() } {
            if let Some(address) = unsafe { address(&entry.Address) } {
                held.push(Held {
                    interface: interface.clone(),
                    address,
                    prefix: entry.OnLinkPrefixLength,
                });
            }
            unicast = entry.Next;
        }
        let mut router = adapter.FirstGatewayAddress;
        // SAFETY: as for the adapters.
        while let Some(entry) = unsafe { router.as_ref() } {
            routers.extend(unsafe { address(&entry.Address) });
            router = entry.Next;
        }
        next = adapter.Next;
    }
    own_addresses(&held, &routers)
}

/// The system's list of adapters; `u64` because its entries hold pointers.
fn adapters() -> Option<Vec<u64>> {
    let flags = GAA_FLAG_INCLUDE_GATEWAYS
        | GAA_FLAG_SKIP_ANYCAST
        | GAA_FLAG_SKIP_MULTICAST
        | GAA_FLAG_SKIP_DNS_SERVER;
    let mut bytes: u32 = 16 * 1024;
    // The list can grow between two calls, so the size it asks for may be too small again.
    for _ in 0..4 {
        let mut buffer = vec![0u64; (bytes as usize).div_ceil(8)];
        let list = buffer.as_mut_ptr().cast();
        // SAFETY: the buffer holds at least `bytes` bytes and is aligned for the entries.
        let result = unsafe {
            GetAdaptersAddresses(u32::from(AF_UNSPEC), flags, null(), list, &raw mut bytes)
        };
        match result {
            NO_ERROR => return Some(buffer),
            ERROR_BUFFER_OVERFLOW => {}
            _ => return None,
        }
    }
    None
}

/// # Safety
/// `from` must point at a socket address of the length it names, or be null.
unsafe fn address(from: &SOCKET_ADDRESS) -> Option<IpAddr> {
    // SAFETY: the family says which of the two forms the address has.
    unsafe {
        match from.lpSockaddr.as_ref()?.sa_family {
            AF_INET => {
                let v4 = from.lpSockaddr.cast::<SOCKADDR_IN>().read_unaligned();
                Some(IpAddr::from(v4.sin_addr.S_un.S_addr.to_ne_bytes()))
            }
            AF_INET6 => {
                let v6 = from.lpSockaddr.cast::<SOCKADDR_IN6>().read_unaligned();
                Some(IpAddr::from(v6.sin6_addr.u.Byte))
            }
            _ => None,
        }
    }
}

/// # Safety
/// `from` must point at UTF-16 that ends in a zero, or be null.
unsafe fn text(from: *const u16) -> String {
    if from.is_null() {
        return String::new();
    }
    // SAFETY: the zero at the end is reached before the memory ends.
    unsafe {
        let length = (0..).take_while(|at| *from.add(*at) != 0).count();
        String::from_utf16_lossy(std::slice::from_raw_parts(from, length))
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn this_computer_can_be_read() {
        let own = super::read().expect("this computer has addresses");
        println!("refused here: {own:?}");
    }
}
