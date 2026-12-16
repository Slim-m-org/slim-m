// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The one-use tickets that let a page open its socket without ever holding a session token.
//! A ticket is random, kept only as a hash, and bound to who asked and for which room.

use std::collections::HashMap;
use std::sync::{Mutex, PoisonError};
use std::time::Duration;

use crate::auth::{generate_secret, hash_secret};
use crate::ids::{ChannelId, SessionId, UserId};

/// Tickets that may be waiting to be used, across the deployment.
const MAX_OUTSTANDING: usize = 4096;
/// The size past which expired tickets are swept on the next mint.
const SWEEP_AT: usize = 512;

/// What a ticket is good for: one seat for one member in one module's room in one channel.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Grant {
    pub(crate) user: UserId,
    pub(crate) session: SessionId,
    pub(crate) channel: ChannelId,
    pub(crate) module_id: String,
}

struct Entry {
    grant: Grant,
    expires_at_ms: i64,
}

#[derive(Default)]
pub(super) struct Tickets {
    held: Mutex<HashMap<String, Entry>>,
}

impl Tickets {
    /// A new ticket and when it lapses, or `None` while too many are waiting.
    pub(super) fn mint(&self, grant: Grant, ttl: Duration, now_ms: i64) -> Option<(String, i64)> {
        let ticket = generate_secret();
        let expires_at_ms = now_ms.saturating_add(i64::try_from(ttl.as_millis()).unwrap_or(0));
        let mut held = self.held.lock().unwrap_or_else(PoisonError::into_inner);
        if held.len() >= SWEEP_AT {
            held.retain(|_, e| e.expires_at_ms > now_ms);
        }
        if held.len() >= MAX_OUTSTANDING {
            return None;
        }
        held.insert(
            hash_secret(&ticket),
            Entry {
                grant,
                expires_at_ms,
            },
        );
        Some((ticket, expires_at_ms))
    }

    /// The grant a ticket carries, once: it is gone whether or not it had lapsed.
    pub(super) fn redeem(&self, ticket: &str, now_ms: i64) -> Option<Grant> {
        let entry = self
            .held
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .remove(&hash_secret(ticket))?;
        (entry.expires_at_ms > now_ms).then_some(entry.grant)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn grant(module: &str) -> Grant {
        Grant {
            user: UserId::generate(),
            session: SessionId::generate(),
            channel: ChannelId::generate(),
            module_id: module.to_owned(),
        }
    }

    #[test]
    fn a_ticket_works_once_and_only_for_its_grant() {
        let tickets = Tickets::default();
        let wanted = grant("arena");
        let (ticket, _) = tickets
            .mint(wanted.clone(), Duration::from_secs(60), 1000)
            .unwrap();
        assert_eq!(tickets.redeem(&ticket, 1001), Some(wanted));
        assert_eq!(tickets.redeem(&ticket, 1002), None);
        assert_eq!(tickets.redeem("not-a-ticket", 1002), None);
    }

    #[test]
    fn a_lapsed_ticket_is_refused_and_spent() {
        let tickets = Tickets::default();
        let (ticket, expires) = tickets
            .mint(grant("arena"), Duration::from_secs(1), 0)
            .unwrap();
        assert_eq!(expires, 1000);
        assert_eq!(tickets.redeem(&ticket, 1000), None);
        assert_eq!(tickets.redeem(&ticket, 1), None);
    }

    #[test]
    fn minting_stops_while_too_many_wait() {
        let tickets = Tickets::default();
        for _ in 0..MAX_OUTSTANDING {
            assert!(
                tickets
                    .mint(grant("a"), Duration::from_secs(60), 0)
                    .is_some()
            );
        }
        assert!(
            tickets
                .mint(grant("a"), Duration::from_secs(60), 0)
                .is_none()
        );
        assert!(
            tickets
                .mint(grant("a"), Duration::from_secs(60), 61_000)
                .is_some()
        );
    }
}
