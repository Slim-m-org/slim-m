// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Resting, stopping for good, and going on after this process was restarted.

use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};

use super::problem::{DISCORD_AWAY, Problem, SERVER_PROBLEM};
use super::{Imports, Refusal, Status};
use crate::state::AppState;
use crate::store::discord_import::{Import, ImportState, Origin, Phase};

/// Between tries while Discord is out of reach.
const RECONNECT_EVERY: Duration = Duration::from_secs(30);
const ONE_TRY: Duration = Duration::from_secs(2 * 60);
/// Then the copy pauses and says so, and whoever sees it decides when to go on.
const GIVES_UP_AFTER: Duration = Duration::from_secs(60 * 60);

/// After a restart: a copy that was running goes on, a resting one listens for its end again.
/// Where none ever was, nothing of this runs until one begins.
pub fn spawn_resume(state: AppState) {
    crate::blocking::detached(async move {
        match state.store.has_had_discord_copy().await {
            Ok(false) => return,
            Ok(true) => {}
            Err(err) => tracing::error!(error = %err, "could not look for a Discord import"),
        }
        // Before the copy goes on: it hands out numbers, and none may be somebody's already.
        if let Err(err) = crate::discord::settle_old_numbers(&state.store).await {
            tracing::error!(error = %err, "places that share a Discord number still do");
        }
        super::slack::tidy(&state).await;
        super::removal::spawn(state.clone());
        super::gone::spawn(state.clone());
        let turn = state.discord_imports.0.mending.clone().lock_owned().await;
        super::mend::spawn(state.clone(), turn);
        state.discord_imports.watch(&state);
        if let Err(err) = super::sweep(&state).await {
            tracing::error!(error = %err, "claims and removals of imported people could not go on");
        }
        let began = Instant::now();
        while go_on(&state, began.elapsed()).await {
            tokio::time::sleep(RECONNECT_EVERY).await;
        }
    });
}

/// An agreement that was not given yet waits for a new code. A file only waits to be read.
fn goes_on(import: &Import) -> bool {
    let is_agreed = import.phase != Phase::Agreement || import.origin == Origin::Slack;
    !import.state.is_over() && is_agreed
}

/// One try to go on with a copy after a restart, when others have failed for `tried_for`. Says
/// whether to try again.
pub async fn go_on(state: &AppState, tried_for: Duration) -> bool {
    let imports = &state.discord_imports;
    let import = match state.store.latest_discord_import().await {
        Ok(Some(import)) if goes_on(&import) => import,
        Ok(_) => return false,
        Err(err) => {
            tracing::error!(error = %err, "could not look for an unfinished Discord import");
            return false;
        }
    };
    let is_running = import.state == ImportState::Running;
    let once = async {
        match is_running {
            true => imports.start(state, None).await.map(drop),
            false => imports.woken(state).await.map(drop),
        }
    };
    let result = tokio::time::timeout(ONE_TRY, once).await;
    let is_refused = matches!(result, Ok(Err(Refusal::Conflict(_))));
    let why = match result {
        Ok(Ok(()) | Err(Refusal::NotOwner)) => return false,
        Ok(Err(Refusal::Conflict(why))) => Problem::new(SERVER_PROBLEM, why),
        Ok(Err(Refusal::Internal(err))) => {
            tracing::error!(error = %err, "Discord import could not go on");
            let why = "this server had a problem; its log says more";
            Problem::new(SERVER_PROBLEM, why)
        }
        Ok(Err(Refusal::Discord(why))) => Problem::new(DISCORD_AWAY, why),
        Ok(Err(Refusal::Host(_))) => {
            Problem::new(DISCORD_AWAY, "whoever hosts this Space does not answer")
        }
        Ok(Err(Refusal::Read(why))) => why.into(),
        Err(_) => Problem::new(DISCORD_AWAY, "Discord does not answer"),
    };
    // It waits for the rest of a file, and whoever uploads it goes on by themselves.
    if import.state == ImportState::Waiting {
        return false;
    }
    if !is_refused && tried_for < GIVES_UP_AFTER {
        tracing::warn!(?why, "Discord import could not go on yet");
        return true;
    }
    // Nobody works on it, so it must not say that somebody does.
    if is_running && !imports.is_working(import.id).await {
        let store = &state.store;
        let paused = store.pause_discord_import(import.id, Some(why.kept()));
        match paused.await {
            Ok(true) => super::tell::owner(state, import.id),
            Ok(false) => {}
            Err(err) => {
                tracing::error!(error = %err, "a Discord import that cannot go on still says it runs");
            }
        }
    }
    false
}

impl Imports {
    /// Ends a copy that nobody goes on with, from now on; asked again it does nothing.
    pub(super) fn watch(&self, state: &AppState) {
        if !self.0.is_watched.swap(true, Ordering::Relaxed) {
            super::expire::spawn(state.clone());
            super::emoji::spawn(state.clone());
        }
    }

    pub async fn pause(&self, state: &AppState) -> Result<Status, Refusal> {
        let import = self.open_import(state).await?;
        if import.state != ImportState::Running {
            return Err(Refusal::Conflict("the copy is not running"));
        }
        if !self.put_down(state, import.id).await? {
            return Err(Refusal::Conflict("the copy is not running"));
        }
        self.shown(state).await
    }

    /// Stops for good and deletes the token. What is copied stays, and another copy goes on from it.
    pub async fn cancel(&self, state: &AppState) -> Result<Status, Refusal> {
        // Asked again because an answer got lost, it says the same and clears what is left.
        let last = state.store.latest_discord_import().await?;
        let is_open = |import: &Import| !import.state.is_over();
        let is_cancelled = |import: &Import| import.state == ImportState::Cancelled;
        let import = last.filter(|import| is_open(import) || is_cancelled(import));
        let import = import.ok_or(Refusal::Conflict("there is no copy going on"))?;
        self.finish_as_asked(state, import.id, (ImportState::Cancelled, None))
            .await?;
        self.shown(state).await
    }
}
