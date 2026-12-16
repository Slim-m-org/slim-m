// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The sockets that have not said hello yet, counted so they cannot crowd out seated players.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, PoisonError};

/// Sockets one address may hold before its hello.
pub(super) const PER_ADDRESS: usize = 4;
/// Sockets the whole deployment may hold before their hello, well under the connection cap.
pub(super) const TOTAL: usize = 64;

#[derive(Default)]
struct Counts {
    by_address: HashMap<String, usize>,
    total: usize,
}

/// The pre-hello count, shared by every socket.
#[derive(Default)]
pub(super) struct Pending {
    counts: Arc<Mutex<Counts>>,
}

/// One pre-hello socket, released when dropped.
pub(super) struct PendingGuard {
    counts: Arc<Mutex<Counts>>,
    address: String,
}

impl Pending {
    pub(super) fn hold(&self, address: &str) -> Option<PendingGuard> {
        let mut counts = self.counts.lock().unwrap_or_else(PoisonError::into_inner);
        if counts.total >= TOTAL
            || counts.by_address.get(address).copied().unwrap_or(0) >= PER_ADDRESS
        {
            return None;
        }
        counts.total += 1;
        *counts.by_address.entry(address.to_owned()).or_insert(0) += 1;
        Some(PendingGuard {
            counts: Arc::clone(&self.counts),
            address: address.to_owned(),
        })
    }
}

impl Drop for PendingGuard {
    fn drop(&mut self) {
        let mut counts = self.counts.lock().unwrap_or_else(PoisonError::into_inner);
        counts.total = counts.total.saturating_sub(1);
        if let Some(held) = counts.by_address.get_mut(&self.address) {
            *held = held.saturating_sub(1);
            if *held == 0 {
                counts.by_address.remove(&self.address);
            }
        }
    }
}

/// The pre-hello pool must leave room for seated players.
const _: () = assert!(TOTAL < crate::http::web_relay::registry::MAX_CONNECTIONS);

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_address_holds_its_share_and_gives_it_back() {
        let pending = Pending::default();
        let held: Vec<_> = (0..PER_ADDRESS)
            .map(|_| pending.hold("a").unwrap())
            .collect();
        assert!(pending.hold("a").is_none());
        assert!(pending.hold("b").is_some());
        drop(held);
        assert!(pending.hold("a").is_some());
    }

    #[test]
    fn the_deployment_total_stays_under_the_connection_cap() {
        let pending = Pending::default();
        let held: Vec<_> = (0..TOTAL)
            .map(|i| pending.hold(&format!("addr{i}")).unwrap())
            .collect();
        assert!(pending.hold("late").is_none());
        drop(held);
        assert!(pending.hold("late").is_some());
    }
}
