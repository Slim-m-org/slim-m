// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The devices a member's call was taken over from. Their Leave ends nothing: the call is on the
//! device that took it. In memory, since it matters for the moment between a takeover and the
//! old device hearing of it.

use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};

use crate::ids::{DeviceId, UserId};

#[derive(Clone, Default)]
pub struct LeftBehind(Arc<Mutex<HashMap<UserId, HashSet<DeviceId>>>>);

impl LeftBehind {
    /// `user` pressed Join on `now`; `before` is the device that held their call until then.
    pub fn took_over(&self, user: UserId, now: DeviceId, before: Option<DeviceId>) {
        let mut held = self.lock();
        let devices = held.entry(user).or_default();
        devices.extend(before);
        devices.remove(&now);
        if devices.is_empty() {
            held.remove(&user);
        }
    }

    pub fn holds(&self, user: UserId, device: DeviceId) -> bool {
        self.lock()
            .get(&user)
            .is_some_and(|devices| devices.contains(&device))
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<UserId, HashSet<DeviceId>>> {
        self.0
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }
}
