// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Resting, stopping for good, and going on after this process was restarted.

use std::time::Duration;

use super::problem::SERVER_PROBLEM;
use super::{Imports, Refusal, Status};
use crate::state::AppState;
use crate::store::discord_import::{ImportState, Phase};

/// Between tries while Discord is out of reach.
const RECONNECT_EVERY: Duration = Duration::from_secs(30);

/// After a restart: a copy that was running goes on, a resting one listens for its end again.
pub fn spawn_resume(state: AppState) {
    super::removal::spawn(state.clone());
    super::gone::spawn(state.clone());
    super::expire::spawn(state.clone());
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
                _ => {
                    let mut live = imports.0.live.lock().await;
                    imports.woken(&state, &mut live, &import).await
                }
            };
            match result {
                Err(Refusal::Discord(why)) => {
                    tracing::warn!(why, "Discord import waits for Discord")
                }
                Err(Refusal::Read(why)) => {
                    tracing::warn!(%why, "Discord import waits for Discord")
                }
                Err(Refusal::Internal(err)) => {
                    tracing::error!(error = %err, "Discord import could not go on")
                }
                Err(Refusal::Conflict(why)) if import.state == ImportState::Running => {
                    // Nobody works on it, so it must not say that somebody does.
                    if !imports.is_working(import.id).await {
                        let store = &state.store;
                        let paused = store
                            .rest_discord_import(import.id, (SERVER_PROBLEM, why))
                            .await;
                        if let Err(err) = paused {
                            tracing::error!(error = %err, "a Discord import that cannot go on still says it runs");
                        }
                    }
                    return;
                }
                Ok(()) | Err(Refusal::Conflict(_)) => return,
            }
            tokio::time::sleep(RECONNECT_EVERY).await;
        }
    });
}

impl Imports {
    pub async fn pause(&self, state: &AppState) -> Result<Status, Refusal> {
        let import = self.open_import(state).await?;
        if import.state != ImportState::Running {
            return Err(Refusal::Conflict("the copy is not running"));
        }
        if let Some(live) = self.0.live.lock().await.as_mut()
            && let Some(work) = live.work.take()
        {
            work.abort();
        }
        state
            .store
            .set_discord_import_state(import.id, ImportState::Paused, None)
            .await?;
        self.shown(state).await
    }

    /// Stops for good and deletes the token. What is copied stays, and another copy goes on from it.
    pub async fn cancel(&self, state: &AppState) -> Result<Status, Refusal> {
        // Asked again because an answer got lost, it says the same.
        let last = state.store.latest_discord_import().await?;
        if last.is_some_and(|import| import.state == ImportState::Cancelled) {
            return self.shown(state).await;
        }
        let import = self.open_import(state).await?;
        self.forget(import.id).await;
        state
            .store
            .end_discord_import(import.id, ImportState::Cancelled, None, None)
            .await?;
        self.shown(state).await
    }
}
