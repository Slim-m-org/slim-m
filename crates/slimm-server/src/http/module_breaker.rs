// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The circuit breaker for runs the host starts (events and schedules): after
//! [`FAILURE_LIMIT`] failed runs in a row the module is disabled with a stated
//! reason and an audit row, and any success starts the count over.

use serde_json::json;

use super::AppState;
use super::module_commands::CommandOutcome;
use super::module_run::RunKind;
use crate::module_runtime::RunError;
use crate::store::{InstalledModule, RunResult};

/// Consecutive failed background runs that turn a module off.
pub(crate) const FAILURE_LIMIT: i64 = 5;
/// The audit action for a module the breaker disabled.
pub(crate) const AUTO_DISABLE_ACTION: &str = "module.auto_disable";
const MAX_REASON_CHARS: usize = 300;

/// A full lane is the host's load, not the module's fault.
pub(super) fn was_turned_away(outcome: &CommandOutcome) -> bool {
    outcome.host_failed && outcome.payload == RunError::Busy.to_string()
}

/// Whether the host's load, not the module, ended a run. A hook has no host call to wait in, so
/// one still running at its wall clock limit with fuel left was not given the processor.
pub(super) fn was_host_load(kind: RunKind, outcome: &CommandOutcome) -> bool {
    let out_of_time = outcome.host_failed && outcome.payload == RunError::Timeout.to_string();
    was_turned_away(outcome) || (kind == RunKind::Hook && out_of_time)
}

/// Counts one finished background run against `module`.
pub(super) async fn note_background_run(
    state: &AppState,
    module: &InstalledModule,
    (kind, result): (RunKind, &RunResult),
    (outcome, keep_on): (Option<&CommandOutcome>, bool),
) {
    if outcome.is_some_and(|o| was_host_load(kind, o)) {
        return;
    }
    let noted = match (result, keep_on) {
        (RunResult::Ok, true) => state.store.record_module_hook_ok(&module.id).await,
        (RunResult::Ok, false) => state.store.record_module_background_ok(&module.id).await,
        (RunResult::Failed(_), true) => keep_on_failure(state, module).await,
        (RunResult::Failed(error), false) => count_failure(state, module, error).await,
    };
    if let Err(err) = noted {
        tracing::warn!(%err, module = %module.id, "could not update a module's failure count");
    }
}

/// A fail-closed hook that keeps failing stays on and raises the alert, counted apart from the module's other runs.
async fn keep_on_failure(state: &AppState, module: &InstalledModule) -> anyhow::Result<()> {
    let streak = state.store.record_module_hook_failure(&module.id).await?;
    if streak >= FAILURE_LIMIT {
        raise_alert(state, module, &format!("{} keeps failing its checks ({streak} in a row). It stays on because its hook refuses what it cannot check.", module.name)).await;
    }
    Ok(())
}

async fn count_failure(
    state: &AppState,
    module: &InstalledModule,
    error: &str,
) -> anyhow::Result<()> {
    let streak = state
        .store
        .record_module_background_failure(&module.id)
        .await?;
    if streak < FAILURE_LIMIT {
        return Ok(());
    }
    let reason = disabled_reason(streak, error);
    if !state
        .store
        .disable_module_for_failures(&module.id, &reason)
        .await?
    {
        return Ok(());
    }
    tracing::warn!(module = %module.id, streak, "disabled a module after repeated failed runs");
    let said = format!(
        "{} was turned off after {streak} failed runs in a row.",
        module.name
    );
    raise_alert(state, module, &said).await;
    super::module_rooms::end_module(state, &module.id);
    crate::call_audio::runtime::end_module_sessions(
        state,
        &module.id,
        crate::call_audio::session::EndReason::ModuleDisabled,
    )
    .await;
    let detail = json!({ "consecutive_failures": streak }).to_string();
    state
        .store
        .record_admin_change_by(
            module.bot_user_id,
            AUTO_DISABLE_ACTION,
            Some(&module.id),
            &detail,
        )
        .await?;
    Ok(())
}

async fn raise_alert(state: &AppState, module: &InstalledModule, detail: &str) {
    crate::admin_alerts::Notifier::from_state(state)
        .raise(
            crate::admin_alerts::AlertKind::ModuleBreaker,
            &module.id,
            detail,
        )
        .await;
}

fn disabled_reason(streak: i64, error: &str) -> String {
    let text =
        format!("Turned off after {streak} failed background runs in a row. Last error: {error}");
    text.chars().take(MAX_REASON_CHARS).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_reason_is_bounded_and_names_the_streak() {
        let reason = disabled_reason(5, &"x".repeat(1000));
        assert_eq!(reason.chars().count(), MAX_REASON_CHARS);
        assert!(reason.contains("5 failed background runs"));
    }

    #[test]
    fn only_a_full_lane_is_not_the_modules_fault() {
        let busy = CommandOutcome::host_failure(RunError::Busy.to_string());
        let trap = CommandOutcome::host_failure("module trapped".into());
        assert!(was_turned_away(&busy));
        assert!(!was_turned_away(&trap));
        assert!(was_host_load(RunKind::Hook, &busy));
        assert!(!was_host_load(RunKind::Hook, &trap));
    }

    #[test]
    fn a_hook_past_its_wall_clock_is_not_the_modules_fault_but_its_fuel_is() {
        let of = |err: RunError| CommandOutcome::host_failure(err.to_string());
        assert!(was_host_load(RunKind::Hook, &of(RunError::Timeout)));
        assert!(!was_host_load(RunKind::Background, &of(RunError::Timeout)));
        let looped = RunError::ResourceLimited("exceeded its fuel (CPU) budget".into());
        assert!(!was_host_load(RunKind::Hook, &of(looped)));
    }
}
