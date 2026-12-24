// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Bounds on sockets: before they prove who they are, and how long a proven one may stay silent.

use std::collections::HashMap;
use std::net::Ipv6Addr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use super::Hub;
use crate::ids::UserId;

/// How many unauthenticated sockets one address may hold open at once. A real client has one,
/// briefly, so this only ever refuses a flood.
const MAX_PENDING_PER_ADDRESS: usize = 8;

/// The same for the bot gateway. A library opens a connection for every part of a bot at once
/// and lets them wait for their turn to sign in, and one host may run several bots or restart
/// one while the old copy still runs.
const MAX_PENDING_BOTS_PER_ADDRESS: usize = 48;

/// How many unauthenticated sockets one IPv6 /48 may hold, as a multiple of the per-address share.
const PREFIX_SHARE: usize = 4;

/// The part of the connection ceiling unauthenticated sockets may hold between them, as a divisor.
const PENDING_POOL_DIVISOR: usize = 4;

/// How many live sockets one human account may hold.
const MAX_SOCKETS_PER_USER: usize = 16;

/// How many live sockets one bot or connector account may hold.
const MAX_SOCKETS_PER_BOT: usize = 64;

/// How long a freshly connected socket has to send its `hello` before it is dropped.
const AUTH_DEADLINE: Duration = Duration::from_secs(10);

/// How many times as long a bot may take, whose library waits for its turn on the open socket.
const BOT_PATIENCE: u32 = 3;

/// How long an authenticated socket may send nothing at all before it is treated as dead.
/// The client pings every 20 s, so this tolerates a throttled background tab with room to spare.
const LIVENESS_DEADLINE: Duration = Duration::from_secs(90);

/// Live pre-auth sockets, counted per address key, per wider network prefix, and in all.
#[derive(Default)]
struct Pending {
    by_key: HashMap<String, usize>,
    by_prefix: HashMap<String, usize>,
    total: usize,
}

impl Pending {
    fn release(&mut self, key: &str) {
        decrement(&mut self.by_key, key);
        decrement(&mut self.by_prefix, &prefix_of(key));
        self.total = self.total.saturating_sub(1);
    }
}

fn decrement(counts: &mut HashMap<String, usize>, key: &str) {
    if let Some(count) = counts.get_mut(key) {
        *count -= 1;
        if *count == 0 {
            counts.remove(key);
        }
    }
}

/// The key an IPv6 `/64` address key rolls up to (its `/48`); any other key is its own prefix.
fn prefix_of(key: &str) -> String {
    key.strip_prefix("ip:")
        .and_then(|rest| rest.strip_suffix("/64"))
        .and_then(|addr| addr.parse::<Ipv6Addr>().ok())
        .map(|addr| {
            let masked = u128::from(addr) & !((1u128 << 80) - 1);
            format!("ip:{}/48", Ipv6Addr::from(masked))
        })
        .unwrap_or_else(|| key.to_owned())
}

/// The limits on pre-auth sockets, and the live count of them.
#[derive(Clone)]
pub(super) struct Handshake {
    pending: Arc<Mutex<Pending>>,
    pending_bots: Arc<Mutex<Pending>>,
    sockets: Arc<Mutex<HashMap<UserId, usize>>>,
    per_address: usize,
    deadline: Duration,
    liveness: Duration,
}

impl Handshake {
    pub(super) fn new() -> Self {
        Self {
            pending: Arc::default(),
            pending_bots: Arc::default(),
            sockets: Arc::default(),
            per_address: MAX_PENDING_PER_ADDRESS,
            deadline: AUTH_DEADLINE,
            liveness: LIVENESS_DEADLINE,
        }
    }
}

/// One address's claim on a pre-auth socket; dropping it frees the claim.
pub struct PendingGuard {
    pending: Arc<Mutex<Pending>>,
    key: String,
}

impl PendingGuard {
    /// The address key this claim was made under.
    pub fn address(&self) -> &str {
        &self.key
    }
}

impl Drop for PendingGuard {
    fn drop(&mut self) {
        let mut pending = self
            .pending
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        pending.release(&self.key);
    }
}

/// One authenticated socket's claim on its account's share; dropping it frees the claim.
pub struct UserSocketGuard {
    sockets: Arc<Mutex<HashMap<UserId, usize>>>,
    user_id: UserId,
}

impl Drop for UserSocketGuard {
    fn drop(&mut self) {
        let mut sockets = self
            .sockets
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if let Some(count) = sockets.get_mut(&self.user_id) {
            *count -= 1;
            if *count == 0 {
                sockets.remove(&self.user_id);
            }
        }
    }
}

impl Hub {
    /// Builds a hub with non-default pre-auth limits, so a test can hit the cap or the
    /// deadline in milliseconds.
    pub fn with_handshake_limits(per_address: usize, deadline: Duration) -> Self {
        Self {
            handshake: Handshake {
                per_address,
                deadline,
                ..Handshake::new()
            },
            ..Self::new()
        }
    }

    /// Builds a hub that drops a silent authenticated socket after `deadline`, so a test need not wait out the real one.
    pub fn with_liveness_deadline(deadline: Duration) -> Self {
        Self {
            handshake: Handshake {
                liveness: deadline,
                ..Handshake::new()
            },
            ..Self::new()
        }
    }

    /// Claims one of `key`'s pre-auth socket slots, or `None` if it, its network prefix or the
    /// shared pre-auth pool is holding its share.
    pub fn try_hold_pending(&self, key: &str) -> Option<PendingGuard> {
        self.hold(&self.handshake.pending, key, self.handshake.per_address)
    }

    /// The same for the front door itself, which brings many sockets back at once from one address.
    pub(crate) fn try_hold_pending_door(&self) -> Option<PendingGuard> {
        let pool = (self.max_connections / PENDING_POOL_DIVISOR).max(1);
        self.hold(&self.handshake.pending, "door", pool)
    }

    /// The same on the bot gateway, which has a count and a pool of its own.
    pub fn try_hold_pending_bot(&self, key: &str) -> Option<PendingGuard> {
        let places = &self.handshake.pending_bots;
        self.hold(places, key, MAX_PENDING_BOTS_PER_ADDRESS)
    }

    fn hold(
        &self,
        places: &Arc<Mutex<Pending>>,
        key: &str,
        per_address: usize,
    ) -> Option<PendingGuard> {
        let prefix = prefix_of(key);
        let pool = (self.max_connections / PENDING_POOL_DIVISOR).max(1);
        let mut pending = places
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let over_key = pending.by_key.get(key).copied().unwrap_or(0) >= per_address;
        let over_prefix =
            pending.by_prefix.get(&prefix).copied().unwrap_or(0) >= per_address * PREFIX_SHARE;
        if over_key || over_prefix || pending.total >= pool {
            return None;
        }
        *pending.by_key.entry(key.to_owned()).or_insert(0) += 1;
        *pending.by_prefix.entry(prefix).or_insert(0) += 1;
        pending.total += 1;
        Some(PendingGuard {
            pending: places.clone(),
            key: key.to_owned(),
        })
    }

    /// Claims one of an authenticated account's socket slots, or `None` if it holds its whole share.
    pub fn try_hold_user_socket(&self, user_id: UserId, bot: bool) -> Option<UserSocketGuard> {
        let cap = if bot {
            MAX_SOCKETS_PER_BOT
        } else {
            MAX_SOCKETS_PER_USER
        };
        let mut sockets = self
            .handshake
            .sockets
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let count = sockets.entry(user_id).or_insert(0);
        if *count >= cap {
            return None;
        }
        *count += 1;
        Some(UserSocketGuard {
            sockets: self.handshake.sockets.clone(),
            user_id,
        })
    }

    /// How long a new socket has to send its `hello`.
    pub fn auth_deadline(&self) -> Duration {
        self.handshake.deadline
    }

    /// How long a bot's new socket has to sign in or resume.
    pub fn bot_auth_deadline(&self) -> Duration {
        self.handshake.deadline * BOT_PATIENCE
    }

    /// How long an authenticated socket may send nothing before it is closed.
    pub fn liveness_deadline(&self) -> Duration {
        self.handshake.liveness
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bots_wait_in_a_place_of_their_own() {
        let hub = Hub::new();
        let mut waiting: Vec<_> = (0..2 * 16)
            .map(|_| hub.try_hold_pending_bot("ip:192.0.2.1"))
            .collect();
        assert!(
            waiting.iter().all(Option::is_some),
            "two copies of a large bot"
        );
        assert!(hub.try_hold_pending("ip:192.0.2.1").is_some());
        while waiting.len() < MAX_PENDING_BOTS_PER_ADDRESS {
            waiting.push(hub.try_hold_pending_bot("ip:192.0.2.1"));
        }
        assert!(hub.try_hold_pending_bot("ip:192.0.2.1").is_none());
        assert!(hub.try_hold_pending_bot("ip:192.0.2.2").is_some());
        waiting.pop();
        assert!(hub.try_hold_pending_bot("ip:192.0.2.1").is_some());
    }
}
