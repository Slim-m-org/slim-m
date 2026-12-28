// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Tells a replayed idempotent write from a second, different change to the same target.

use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

use sha2::{Digest, Sha256};

const WINDOW: Duration = Duration::from_secs(30);

/// The latest write in a slot.
struct Latest {
    values: [u8; 32],
    /// [`Seen::overwrites`] as this write left it.
    overwrites: u64,
    at: Instant,
}

#[derive(Default)]
struct Seen {
    writes: HashMap<[u8; 32], Latest>,
    /// Counts overwrite changes: several routes write the same rows, so any one ends every other's replay.
    overwrites: u64,
}

fn seen() -> &'static Mutex<Seen> {
    static SEEN: OnceLock<Mutex<Seen>> = OnceLock::new();
    SEEN.get_or_init(Mutex::default)
}

/// The identity of one write: who, what, on which target, with which values.
pub struct Write<'a> {
    pub actor: &'a str,
    pub path: &'a str,
    pub action: &'a str,
    pub target: Option<&'a str>,
    /// The request's path parameters, so the slot names the concrete resource.
    pub params: &'a str,
    pub detail: &'a str,
    pub body: &'a str,
}

impl Write<'_> {
    /// One slot per resource, shared by every actor, method and action on it.
    fn slot(&self) -> [u8; 32] {
        digest(&[self.path, self.target.unwrap_or(""), self.params])
    }

    fn values(&self) -> [u8; 32] {
        digest(&[self.actor, self.action, self.detail, self.body])
    }

    /// Whether this is a channel or category overwrite route: single, bulk or sync.
    fn writes_overwrites(&self) -> bool {
        self.path.contains("/overwrites")
    }

    /// Whether this write repeats the latest one in its slot, values included, inside the window.
    pub fn is_replay(&self) -> bool {
        crate::sleep::work::keep_for("audit", WINDOW);
        let now = Instant::now();
        let mut seen = seen()
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        seen.writes
            .retain(|_, latest| now.duration_since(latest.at) < WINDOW);
        let values = self.values();
        let slot = self.slot();
        let shared = self.writes_overwrites();
        let repeats = seen.writes.get(&slot).is_some_and(|latest| {
            latest.values == values && (!shared || latest.overwrites == seen.overwrites)
        });
        if shared && !repeats {
            seen.overwrites += 1;
        }
        let latest = Latest {
            values,
            overwrites: seen.overwrites,
            at: now,
        };
        seen.writes.insert(slot, latest);
        repeats
    }

    /// Forgets the write, so a retry after a failed insert is not taken for a replay.
    pub fn forget(&self) {
        let mut seen = seen()
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        seen.writes.remove(&self.slot());
    }
}

fn digest(parts: &[&str]) -> [u8; 32] {
    let mut hasher = Sha256::new();
    for part in parts {
        hasher.update((part.len() as u64).to_le_bytes());
        hasher.update(part.as_bytes());
    }
    hasher.finalize().into()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn write<'a>(actor: &'a str, action: &'a str, detail: &'a str) -> Write<'a> {
        Write {
            actor,
            path: "/space/dock/modules/{id}/install",
            action,
            target: Some("dice"),
            params: r#"{"id":"dice"}"#,
            detail,
            body: "",
        }
    }

    #[test]
    fn a_write_with_other_fields_to_the_same_resource_ends_the_replay() {
        let actor = "replay-test-slot-sharing";
        assert!(!write(actor, "module.uninstall", "{}").is_replay());
        assert!(!write(actor, "module.install", r#"{"fields":["version"]}"#).is_replay());
        assert!(!write(actor, "module.uninstall", "{}").is_replay());
        assert!(write(actor, "module.uninstall", "{}").is_replay());
    }
}
