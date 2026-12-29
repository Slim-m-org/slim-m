// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The circuit breaker for runs the host starts (events, schedules and hooks): after
//! [`FAILURE_LIMIT`] failed runs in a row the module is disabled with a stated
//! reason and an audit row, and any success starts the count over. Failures on one member's
//! actions count only in part, and by themselves only alert the admins.

use serde_json::json;

use super::AppState;
use super::module_commands::CommandOutcome;
use crate::ids::UserId;
use crate::module_runtime::RunError;
use crate::store::{InstalledModule, RunResult, RunSource};

/// Consecutive failed background runs that turn a module off.
pub(crate) const FAILURE_LIMIT: i64 = 5;
/// The audit action for a module the breaker disabled.
pub(crate) const AUTO_DISABLE_ACTION: &str = "module.auto_disable";
const MAX_REASON_CHARS: usize = 300;

/// A full lane is the host's load, not the module's fault.
pub(super) fn was_turned_away(outcome: &CommandOutcome) -> bool {
    outcome.host_failed && outcome.payload == RunError::Busy.to_string()
}

/// Whether a run was ended by its wall clock limit. For a hook that is the host's load too: it has
/// no host call to wait in, so with fuel left at that limit it was not given the processor.
pub(super) fn was_out_of_time(outcome: &CommandOutcome) -> bool {
    outcome.host_failed && outcome.payload == RunError::Timeout.to_string()
}

/// Counts one finished background run against `module`, on `member`'s action if one caused it.
pub(super) async fn note_background_run(
    state: &AppState,
    module: &InstalledModule,
    member: Option<(UserId, RunSource)>,
    result: &RunResult,
    outcome: Option<&CommandOutcome>,
) {
    if outcome.is_some_and(was_turned_away) {
        return;
    }
    let member = match member {
        Some((user, source)) => Some((counted_as(state, user).await, source)),
        None => None,
    };
    let noted = match result {
        RunResult::Ok => {
            if let Some((sender, source)) = member {
                let senders = state.store.module_senders();
                senders.succeeded(&module.id, sender, source);
            }
            state.store.record_module_background_ok(&module.id).await
        }
        RunResult::Failed(error) => count_failure(state, module, member, error).await,
    };
    if let Err(err) = noted {
        tracing::warn!(%err, module = %module.id, "could not update a module's failure count");
    }
}

async fn counted_as(state: &AppState, user: UserId) -> UserId {
    let sender = state.store.module_sender_for(user).await;
    sender.unwrap_or_else(|err| {
        tracing::warn!(%err, "could not read whose webhook a module run was for");
        user
    })
}

async fn count_failure(
    state: &AppState,
    module: &InstalledModule,
    member: Option<(UserId, RunSource)>,
    error: &str,
) -> anyhow::Result<()> {
    let senders = state.store.module_senders();
    if let Some((sender, source)) = member {
        let failed = senders.failed(&module.id, sender, source);
        if failed.alert {
            raise_failing(state, module).await;
        }
        if !failed.counts {
            return Ok(());
        }
    }
    let recorded = state
        .store
        .record_module_background_failure(&module.id)
        .await;
    if let (Err(_), Some((sender, _))) = (&recorded, member) {
        senders.not_counted(&module.id, sender);
    }
    let streak = recorded?;
    if member.is_some() && !senders.several(&module.id) {
        return Ok(());
    }
    trip(state, module, streak, error).await
}

/// Tells the admins about a run of failures on one member's actions, which leaves the module on.
pub(super) async fn raise_failing(state: &AppState, module: &InstalledModule) {
    let detail = format!(
        "{} failed {FAILURE_LIMIT} times in a row on one member's actions. The module stays on: it is turned off only when it fails for several members.",
        module.name
    );
    crate::admin_alerts::Notifier::from_state(state)
        .raise(
            crate::admin_alerts::AlertKind::ModuleFailing,
            &module.id,
            &detail,
        )
        .await;
}

/// A fail-closed hook that keeps failing stays on and raises the alert, counted apart from the module's other runs.
pub(super) async fn keep_on(state: &AppState, module: &InstalledModule, streak: i64) {
    if streak >= FAILURE_LIMIT {
        raise_alert(state, module, &format!("{} keeps failing its checks ({streak} in a row). It stays on because its hook refuses what it cannot check.", module.name)).await;
    }
}

/// Turns the module off once `streak`, failures already counted, reaches the limit.
pub(super) async fn trip(
    state: &AppState,
    module: &InstalledModule,
    streak: i64,
    error: &str,
) -> anyhow::Result<()> {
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
    super::dock::announce_modules_changed(state);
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
    }

    #[test]
    fn a_wall_clock_stop_is_told_apart_from_running_out_of_fuel() {
        let of = |err: RunError| CommandOutcome::host_failure(err.to_string());
        assert!(was_out_of_time(&of(RunError::Timeout)));
        let looped = RunError::ResourceLimited("exceeded its fuel (CPU) budget".into());
        assert!(!was_out_of_time(&of(looped)));
    }
}
