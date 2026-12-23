// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Running one hook as an ordinary module run on the hook lane. The module is
//! given no host calls, so it can only compute an answer from what it was sent.

use super::budget::{Budget, OUT_OF_WALL};
use super::registry::Entry;
use super::{failure_category, stats_key};
use crate::http::AppState;
use crate::http::module_breaker::was_host_load;
use crate::http::module_run::{HookRun, RunContext, RunKind, RunRequest, run_installed};
use crate::ids::UserId;
use crate::module_runtime::CapabilitySurface;

/// How one hook run ended.
pub(super) enum Verdict {
    /// The module answered; this is its reply text.
    Reply(String),
    /// The module trapped, ran out of budget, answered `ok:false` or answered nonsense.
    Failed(&'static str),
    /// The run could not start or finish through no fault of the module; the limit that was hit.
    Unavailable(&'static str),
}

pub(super) async fn run(
    state: &AppState,
    entry: &Entry,
    (command, caller, input): (&str, UserId, &str),
    budget: &Budget,
) -> Verdict {
    let left = match budget.left() {
        Ok(left) => left,
        Err(limit) => return Verdict::Unavailable(limit),
    };
    let stats_key = stats_key(command, &entry.decl);
    let request = RunRequest {
        caller,
        command,
        input,
        kind: RunKind::Hook,
        context: RunContext::default(),
        hook: Some(HookRun {
            stats_key: &stats_key,
            fail_closed: entry.fail_closed,
            spent: &budget.spent,
        }),
    };
    let run = run_installed(state, &entry.module, &request, CapabilitySurface::Disabled);
    match tokio::time::timeout(left, run).await {
        Err(_) => Verdict::Unavailable(OUT_OF_WALL),
        Ok(Ok(outcome)) if outcome.ok => Verdict::Reply(outcome.payload),
        Ok(Ok(outcome)) if was_host_load(RunKind::Hook, &outcome) => {
            Verdict::Unavailable(failure_category(&outcome))
        }
        Ok(Ok(outcome)) => Verdict::Failed(failure_category(&outcome)),
        Ok(Err(_)) => Verdict::Failed("the module could not be started"),
    }
}
