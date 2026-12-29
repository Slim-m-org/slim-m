// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a trial account may not do, and the sweep that removes idle ones.

use super::AppState;
use super::error::ApiError;
use crate::ids::UserId;

/// The largest upload a trial account may make, whatever the space allows.
pub const TRIAL_ATTACHMENT_MAX_BYTES: u64 = 8 * 1024 * 1024;

/// Refuses a trial account with `reason`; a normal account passes.
pub(super) async fn forbid_trial(
    state: &AppState,
    user: UserId,
    reason: &'static str,
) -> Result<(), ApiError> {
    if state.store.is_trial_account(user).await? {
        return Err(ApiError::ForbiddenBecause(reason));
    }
    Ok(())
}

/// [`super::attachments::effective_attachment_max`], lowered for a trial account.
pub(super) async fn attachment_max_for(state: &AppState, user: UserId) -> Result<u64, ApiError> {
    let max = super::attachments::effective_attachment_max(state).await?;
    if state.store.is_trial_account(user).await? {
        return Ok(max.min(TRIAL_ATTACHMENT_MAX_BYTES));
    }
    Ok(max)
}

/// One pass of the sweep at `now`: deletes every trial account unseen for a week and every account
/// that waited too long to be let in, answering how many trial accounts went. A run with a failure
/// is not recorded, so admins hear of one that keeps failing.
pub async fn run_sweep_pass(state: &AppState, now: i64) -> usize {
    let (idle, mut all_gone) = match state.store.idle_trial_accounts(now).await {
        Ok(idle) => (idle, true),
        Err(err) => {
            tracing::warn!(error = %err, "trial account sweep could not list idle accounts");
            (Vec::new(), false)
        }
    };
    let mut removed = 0;
    for user_id in idle {
        match state.store.close_idle_trial_account(user_id, now).await {
            Ok(None) => {}
            Ok(Some(closed)) => {
                super::members::deleted_account::finish_closed_account(state, user_id, closed)
                    .await;
                removed += 1;
            }
            Err(err) => {
                all_gone = false;
                tracing::warn!(?err, %user_id, "could not delete an idle trial account");
            }
        }
    }
    let (_, none_waits) = super::join_requests::close_each_overdue(state, now).await;
    if all_gone
        && none_waits
        && let Err(err) = state
            .store
            .record_sweep_run("trial_accounts", removed as i64)
            .await
    {
        tracing::warn!(error = %err, "failed to record the trial account sweep");
    }
    removed
}

/// Runs [`run_sweep_pass`] on the background schedule.
pub fn spawn_sweep(state: AppState) {
    let store = state.store.clone();
    crate::sweeps::spawn_recorded_sweep(
        store,
        "trial_accounts",
        crate::sweeps::TRIAL_SWEEP_INTERVAL,
        move || {
            let state = state.clone();
            async move {
                run_sweep_pass(&state, crate::store::now_ms()).await;
            }
        },
    );
}
