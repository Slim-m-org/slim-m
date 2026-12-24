// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! In-process rate limiting.
//!
//! Every review of the auth work flagged the same gap: the expensive endpoints
//! were reachable without any per-caller throttle, so one client could keep the
//! Argon2id permits saturated and lock everyone else out. This is that throttle.
//!
//! The model is a token bucket per (class, key). A class is a traffic kind with
//! its own budget ([`Class`]); a key is whoever the limit applies to, an IP for
//! unauthenticated traffic and a user for authenticated traffic. Buckets refill
//! continuously, so a caller who stays under the sustained rate is never
//! blocked, while a burst is capped.
//!
//! Two bounds keep the limiter itself from becoming the leak it prevents:
//! idle buckets are swept on a schedule, and the map has a ceiling past which
//! new anonymous keys are refused rather than admitted (fail closed, so
//! flooding with fresh keys cannot grow memory without bound or buy free
//! requests). See [`capacity`] for what happens at the ceiling.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

mod capacity;
mod class;
mod class_label;
mod kept;
mod peek;
mod proxy_trust;
pub mod streams;
pub use class::Class;
pub(crate) use kept::KeptBudget;
pub use proxy_trust::{DEFAULT_TRUSTED_PROXIES, ProxyTrust};

/// Most distinct keys tracked at once, across all classes.
const MAX_BUCKETS: usize = 20_000;
/// A bucket untouched for this long is swept.
const IDLE_TTL: Duration = Duration::from_secs(300);
/// How often the sweep runs, checked lazily on access.
const SWEEP_INTERVAL: Duration = Duration::from_secs(60);
/// Fewest seconds between two reclaims of a full map, each of which holds the lock across every bucket.
const RECLAIM_INTERVAL: Duration = Duration::from_secs(1);

#[derive(Debug)]
struct Bucket {
    tokens: f64,
    last: Instant,
}

impl Bucket {
    /// Whether waiting has restored the full burst, so forgetting the bucket loses nothing.
    fn has_refilled(&self, class: Class, now: Instant) -> bool {
        let (burst, refill) = class.budget();
        let elapsed = now.duration_since(self.last).as_secs_f64();
        self.tokens + elapsed * refill >= burst
    }
}

/// How many requests a class has admitted and refused since the process
/// started, for the `/metrics` counters. Lives beside the buckets rather
/// than as its own `Mutex`, since every increment already happens under the
/// same lock a check takes anyway.
#[derive(Debug, Default, Clone, Copy)]
pub struct ClassCounts {
    pub admitted: u64,
    pub refused: u64,
}

struct State {
    buckets: HashMap<(Class, String), Bucket>,
    last_sweep: Instant,
    last_reclaim: Instant,
    counts: HashMap<Class, ClassCounts>,
}

/// How many whole seconds until a refused caller's bucket holds what it asked
/// for, never less than one.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RetryAfter(pub u64);

/// A cloneable handle to the shared limiter.
#[derive(Clone)]
pub struct RateLimiter {
    state: Arc<Mutex<State>>,
    trusted_hops: usize,
    proxies: ProxyTrust,
    streams: streams::StreamSlots,
}

impl Default for RateLimiter {
    fn default() -> Self {
        Self::new()
    }
}

impl RateLimiter {
    pub fn new() -> Self {
        Self::with_trusted_hops(0)
    }

    /// A limiter that trusts `hops` proxies in front of it when keying an
    /// unauthenticated caller. Zero, the default, trusts none and keys on the
    /// TCP peer; see [`RateLimiter::trusted_hops`].
    pub fn with_trusted_hops(trusted_hops: usize) -> Self {
        Self::with_proxy_trust(trusted_hops, ProxyTrust::default())
    }

    /// [`RateLimiter::with_trusted_hops`], believing the forwarded header only from `proxies`.
    pub fn with_proxy_trust(trusted_hops: usize, proxies: ProxyTrust) -> Self {
        Self {
            state: Arc::new(Mutex::new(State {
                buckets: HashMap::new(),
                last_sweep: Instant::now(),
                last_reclaim: Instant::now(),
                counts: HashMap::new(),
            })),
            trusted_hops,
            proxies,
            streams: streams::StreamSlots::default(),
        }
    }

    /// Takes one of `cap` open-stream slots for `key`, or `None` while it holds that many.
    pub fn open_stream(&self, key: &str, cap: usize) -> Option<streams::StreamPermit> {
        self.streams.acquire(key, cap)
    }

    /// How many proxies in front of this server may be believed about who the
    /// caller is.
    ///
    /// Zero means the TCP peer is the only thing believed, which is right for a
    /// directly-exposed server and is what a forwarded header cannot be trusted
    /// for: anyone may send one. Non-zero is an operator asserting they control
    /// that many hops, which makes the address that many places from the *right*
    /// of `X-Forwarded-For` as trustworthy as the peer - a caller can prepend
    /// anything they like to that header and never reach the slot.
    ///
    /// It has to be configurable rather than inferred because nothing in a
    /// request distinguishes a proxy the operator runs from one they do not.
    pub fn trusted_hops(&self) -> usize {
        self.trusted_hops
    }

    /// The peers whose forwarded header is believed at all; see [`ProxyTrust`].
    pub fn trusted_proxies(&self) -> &ProxyTrust {
        &self.proxies
    }

    /// Takes one token for `key` in `class`, returning false if the caller is
    /// over budget and the request should be refused.
    pub fn check(&self, class: Class, key: &str) -> bool {
        self.check_at(class, key, Instant::now())
    }

    /// [`RateLimiter::check`] with an explicit clock, so tests can advance time
    /// without sleeping.
    pub fn check_at(&self, class: Class, key: &str, now: Instant) -> bool {
        self.check_weighted_at(class, key, 1.0, now)
    }

    /// [`RateLimiter::check`], charging `cost` tokens rather than the
    /// implicit one - the mechanism [`Class::CanvasStrokePreview`] uses to
    /// meter bytes instead of requests, by passing the frame's own wire size
    /// as `cost`. A `cost` larger than the class's whole burst is always
    /// refused, rather than admitted against an under-provisioned bucket.
    pub fn check_weighted(&self, class: Class, key: &str, cost: f64) -> bool {
        self.check_weighted_at(class, key, cost, Instant::now())
    }

    /// [`RateLimiter::check_weighted`] with an explicit clock; see
    /// [`RateLimiter::check_at`].
    pub fn check_weighted_at(&self, class: Class, key: &str, cost: f64, now: Instant) -> bool {
        self.admit_at(class, key, cost, now).is_ok()
    }

    /// [`RateLimiter::check`] that says how long to wait when it refuses, so
    /// every 429 can carry a `Retry-After` computed by the same refill
    /// arithmetic that refused it.
    pub fn admit(&self, class: Class, key: &str) -> Result<(), RetryAfter> {
        self.admit_at(class, key, 1.0, Instant::now())
    }

    /// [`RateLimiter::admit`] charging `cost` tokens, for a request that is worth several.
    pub fn admit_weighted(&self, class: Class, key: &str, cost: f64) -> Result<(), RetryAfter> {
        self.admit_at(class, key, cost, Instant::now())
    }

    /// The one admission decision; [`RateLimiter::check_weighted_at`] and
    /// [`RateLimiter::admit`] both read it.
    pub fn admit_at(
        &self,
        class: Class,
        key: &str,
        cost: f64,
        now: Instant,
    ) -> Result<(), RetryAfter> {
        let (burst, refill) = class.budget();
        let wait_for = |deficit: f64| RetryAfter((deficit / refill).ceil().max(1.0) as u64);
        if cost > burst {
            return Err(wait_for(burst));
        }
        let mut state = match self.state.lock() {
            Ok(state) => state,
            // A poisoned lock means another thread panicked mid-update. Fail
            // open rather than wedging every request behind a dead limiter.
            Err(poisoned) => poisoned.into_inner(),
        };

        if now.duration_since(state.last_sweep) >= SWEEP_INTERVAL {
            state.buckets.retain(|(class, _), bucket| {
                now.duration_since(bucket.last) < IDLE_TTL || !bucket.has_refilled(*class, now)
            });
            state.last_sweep = now;
        }

        let map_key = (class, key.to_owned());
        let outcome = match state.buckets.get_mut(&map_key) {
            Some(bucket) => {
                let elapsed = now.duration_since(bucket.last).as_secs_f64();
                bucket.tokens = (bucket.tokens + elapsed * refill).min(burst);
                bucket.last = now;
                if bucket.tokens >= cost {
                    bucket.tokens -= cost;
                    Ok(())
                } else {
                    Err(wait_for(cost - bucket.tokens))
                }
            }
            None => {
                if state.buckets.len() >= MAX_BUCKETS
                    && now.duration_since(state.last_reclaim) >= RECLAIM_INTERVAL
                {
                    capacity::reclaim(&mut state.buckets, now);
                    state.last_reclaim = now;
                }
                // Past the ceiling a fresh anonymous key is refused, so a flood cannot grow memory or buy requests.
                let len = state.buckets.len();
                let full = len >= MAX_BUCKETS && capacity::is_anonymous(key);
                if full || len >= MAX_BUCKETS + capacity::MEMBER_HEADROOM {
                    Err(wait_for(cost))
                } else {
                    state.buckets.insert(
                        map_key,
                        Bucket {
                            tokens: burst - cost,
                            last: now,
                        },
                    );
                    Ok(())
                }
            }
        };
        let entry = state.counts.entry(class).or_default();
        if outcome.is_ok() {
            entry.admitted += 1;
        } else {
            entry.refused += 1;
        }
        outcome
    }

    /// How many buckets are currently tracked. For tests and diagnostics.
    pub fn tracked(&self) -> usize {
        match self.state.lock() {
            Ok(state) => state.buckets.len(),
            Err(poisoned) => poisoned.into_inner().buckets.len(),
        }
    }

    /// Admitted and refused counts for every class, in [`Class::ALL`] order,
    /// for the `/metrics` counters. A class nothing has asked about yet
    /// answers zero rather than being absent, so the exposed series is
    /// stable from the first scrape. One case this cannot see: a
    /// [`Self::check_weighted`] call whose `cost` exceeds the class's own
    /// burst is refused before the lock these counts live behind is ever
    /// taken, since that answer needs no state at all - see
    /// [`Self::check_weighted_at`]'s own early return.
    pub fn counts(&self) -> Vec<(Class, ClassCounts)> {
        let state = match self.state.lock() {
            Ok(state) => state,
            Err(poisoned) => poisoned.into_inner(),
        };
        Class::ALL
            .iter()
            .map(|&class| (class, state.counts.get(&class).copied().unwrap_or_default()))
            .collect()
    }
}
#[cfg(test)]
mod tests;
