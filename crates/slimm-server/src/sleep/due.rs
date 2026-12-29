// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! When this server next has something to do that no visitor brings.

use crate::state::AppState;
use crate::store::{AgeingOut, now_ms};
use crate::sweeps::retention_interval;

/// When a server that sleeps tries again to send files to a store that was away.
const STORE_AGAIN_MS: i64 = 60 * 60 * 1000;

/// The earliest moment anything is due, in the past when it is overdue; `None` when nothing is.
pub async fn next_due(state: &AppState) -> anyhow::Result<Option<i64>> {
    // What rests while the Space is read only is not due: nothing would do it.
    let is_resting = state.hub.is_read_only();
    let mut next = match is_resting {
        true => state.store.next_export_expiry().await?,
        false => state.store.next_appointment().await?,
    };
    let mut sooner = |at: i64| next = Some(next.map_or(at, |next| next.min(at)));
    if !is_resting {
        if let Some(at) = crate::http::module_schedule::next_run(state).await? {
            sooner(at);
        }
        // With push off, the next start drops the rows whenever it comes.
        if state.push.is_enabled()
            && let Some(at) = state.store.next_push_try().await?
        {
            sooner(at);
        }
        if state.push.is_enabled()
            && let Some(at) = state.store.next_join_notice_at(now_ms()).await?
        {
            sooner(at);
        }
    }
    // The store did not hear of a file yet, for nobody sleeps while one is on its way.
    if state.media.second_files().is_some() && state.store.second_files_wait().await? {
        sooner(now_ms() + STORE_AGAIN_MS);
    }
    for AgeingOut { sweep, at } in state.store.ageing_out().await? {
        // Its sweep will not look again before its interval is over.
        let last = state.store.last_sweep_activity(sweep).await?;
        let interval = retention_interval(sweep).as_millis() as i64;
        sooner(last.map_or(at, |last| at.max(last + interval)));
    }
    Ok(next)
}

/// When somebody whose socket the front door keeps turns idle, which the others are told.
pub(super) fn next_idle(state: &AppState) -> Option<i64> {
    // The watch of a connection looks only so often, and may find it that much later.
    let told_within = state.hub.idle_poll_interval();
    let next = state.hub.presence().next_idle(told_within)?;
    Some(now_ms() + next.as_millis() as i64)
}
