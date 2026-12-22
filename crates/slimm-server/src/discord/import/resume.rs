// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Going on after this process was restarted.

use std::time::Duration;

use super::Refusal;
use crate::state::AppState;
use crate::store::discord_import::{ImportState, Phase};

/// Between tries while Discord is out of reach.
const RECONNECT_EVERY: Duration = Duration::from_secs(30);

/// After a restart: a copy that was running goes on, a resting one listens for its end again.
pub fn spawn_resume(state: AppState) {
    tokio::spawn(async move {
        if let Err(err) = super::sweep(&state).await {
            tracing::error!(error = %err, "claims and removals of imported people could not go on");
        }
        let imports = state.discord_imports.clone();
        loop {
            let import = match state.store.latest_discord_import().await {
                Ok(Some(import)) if !import.state.is_over() && import.phase != Phase::Agreement => {
                    import
                }
                Ok(_) => return,
                Err(err) => {
                    tracing::error!(error = %err, "could not look for an unfinished Discord import");
                    return;
                }
            };
            let result = match import.state {
                ImportState::Running => imports.start(&state, None).await.map(drop),
                _ => imports.woken(&state, &import).await,
            };
            match result {
                Err(Refusal::Discord(why)) => {
                    tracing::warn!(why, "Discord import waits for Discord")
                }
                Err(Refusal::Internal(err)) => {
                    tracing::error!(error = %err, "Discord import could not go on")
                }
                Ok(()) | Err(Refusal::Conflict(_)) => return,
            }
            tokio::time::sleep(RECONNECT_EVERY).await;
        }
    });
}
