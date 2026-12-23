// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Resting, stopping for good, and going on after this process was restarted.

use std::time::{Duration, Instant};

use super::live::stop;
use super::problem::{DISCORD_AWAY, Problem, SERVER_PROBLEM};
use super::{Imports, Refusal, Status};
use crate::state::AppState;
use crate::store::discord_import::{ImportState, Phase};

/// Between tries while Discord is out of reach.
const RECONNECT_EVERY: Duration = Duration::from_secs(30);
const ONE_TRY: Duration = Duration::from_secs(2 * 60);
/// Then the copy pauses and says so, and whoever sees it decides when to go on.
const GIVES_UP_AFTER: Duration = Duration::from_secs(60 * 60);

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
        let began = Instant::now();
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
            let is_running = import.state == ImportState::Running;
            let once = async {
                match is_running {
                    true => imports.start(&state, None).await.map(drop),
                    false => imports.woken(&state).await.map(drop),
                }
            };
            let result = tokio::time::timeout(ONE_TRY, once).await;
            let is_refused = matches!(result, Ok(Err(Refusal::Conflict(_))));
            let why = match result {
                Ok(Ok(())) => return,
                Ok(Err(Refusal::Conflict(why))) => Problem::new(SERVER_PROBLEM, why),
                Ok(Err(Refusal::Internal(err))) => {
                    tracing::error!(error = %err, "Discord import could not go on");
                    Problem::new(
                        SERVER_PROBLEM,
                        "this server had a problem; its log says more",
                    )
                }
                Ok(Err(Refusal::Discord(why))) => Problem::new(DISCORD_AWAY, why),
                Ok(Err(Refusal::Read(why))) => why.into(),
                Err(_) => Problem::new(DISCORD_AWAY, "Discord does not answer"),
            };
            if !is_refused && began.elapsed() < GIVES_UP_AFTER {
                tracing::warn!(?why, "Discord import could not go on yet");
                tokio::time::sleep(RECONNECT_EVERY).await;
                continue;
            }
            // Nobody works on it, so it must not say that somebody does.
            if is_running && !imports.is_working(import.id).await {
                let store = &state.store;
                let paused = store
                    .pause_discord_import(import.id, Some(why.kept()))
                    .await;
                if let Err(err) = paused {
                    tracing::error!(error = %err, "a Discord import that cannot go on still says it runs");
                }
            }
            return;
        }
    });
}

impl Imports {
    pub async fn pause(&self, state: &AppState) -> Result<Status, Refusal> {
        let import = self.open_import(state).await?;
        if import.state != ImportState::Running {
            return Err(Refusal::Conflict("the copy is not running"));
        }
        let work = {
            let mut live = self.0.live.lock().await;
            let live = live.as_mut().filter(|live| live.id == import.id);
            live.and_then(|live| live.work.take())
        };
        stop(state, work).await?;
        // Whatever stopped it by itself meanwhile has said why, and that stays.
        if !state.store.pause_discord_import(import.id, None).await? {
            return Err(Refusal::Conflict("the copy is not running"));
        }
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
        self.finish(state, import.id, (ImportState::Cancelled, None))
            .await?;
        self.shown(state).await
    }
}
