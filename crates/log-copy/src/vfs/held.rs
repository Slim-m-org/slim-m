// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which commits wait for the second place, and since when.

use std::collections::BTreeMap;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::Instant;

use log_core::Position;

static HELD: Mutex<BTreeMap<Position, Instant>> = Mutex::new(BTreeMap::new());

fn held() -> MutexGuard<'static, BTreeMap<Position, Instant>> {
    HELD.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Held as long as the commit with this number waits.
pub struct Waits(Position);

impl Waits {
    pub fn new(at: Position, since: Instant) -> Self {
        held().insert(at, since);
        Self(at)
    }
}

impl Drop for Waits {
    fn drop(&mut self) {
        held().remove(&self.0);
    }
}

pub fn longest() -> Option<Instant> {
    held().values().min().copied()
}
