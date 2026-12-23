// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Hooks that let a module stand in front of an action (decision 0100): the
//! interceptor chain on a message before it is stored, and the deny-only
//! permission check. A module never grants anything here; it can only reject,
//! annotate or rewrite a message, or turn an allowed action into a denied one.
//!
//! Every path that stores a member's text calls [`guard_write`] first; the gate
//! test `module_hooks_paths` fails when a new one does not. With no hook
//! installed the cost is one atomic load, see [`Registry`].

mod budget;
mod chain;
mod failure;
mod guard;
mod ledger;
mod module_hooks_admin;
mod permission;
mod registry;
mod rest;
mod round;

pub(crate) use chain::{Draft, HookPoint, Intercepted};
use failure::{failure_category, stats_key};
pub(crate) use guard::{Field, guard_module_post, guard_write};
pub(super) use module_hooks_admin::routes;
pub(crate) use permission::{Action, check_permission};
pub(crate) use registry::Registry;

/// The outer limit on one hook run, whatever its manifest asks for. A hook has no host call to
/// wait in, so [`HOOK_FUEL`] ends its own work long before; only a busy machine gets here.
pub(crate) const HOOK_WALL: std::time::Duration = std::time::Duration::from_secs(2);
/// The budget for one hook run's own work, whatever its manifest asks for: some 10 to 50 ms of processor time.
pub(crate) const HOOK_FUEL: u64 = 10_000_000;
/// Longest reject reason or failure text shown to a sender.
const MAX_REASON_CHARS: usize = 200;

fn short(text: &str) -> String {
    text.chars().take(MAX_REASON_CHARS).collect()
}
