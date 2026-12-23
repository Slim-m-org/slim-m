// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What is in memory of the copy that is not over: the bot that is signed in and whoever works.
//!
//! The lock on it is never held while Discord is asked, so that stopping waits for nobody. Those
//! who sign the bot in take turns by a lock of their own, and look whether the copy is over
//! before they keep it.

use std::sync::Arc;
use std::time::Duration;

use slimm_discord_reader::{Reader, Source};
use tokio::task::{AbortHandle, JoinHandle};
use uuid::Uuid;

use super::code::CodePlace;
use super::counts::Counts;
use super::problem::Problem;
use super::{Imports, Refusal};
use crate::state::AppState;
use crate::store::discord_import::ImportState;

pub(super) const ENDED: Refusal = Refusal::Conflict("the copy has ended");
/// Something that is stopped ends at its next step, which is a write at most.
const LAST_STEP: Duration = Duration::from_secs(10);

pub(super) struct Live {
    pub id: Uuid,
    pub reader: Arc<Reader>,
    code: CodePlace,
    pub source: Option<Arc<dyn Source>>,
    /// Waits for the server's owner to answer the code, and writes the answer down.
    pub answer: Option<JoinHandle<()>>,
    /// Hears of the agreement's end; dropping all this stops it.
    pub listening: Option<AbortHandle>,
    pub work: Option<JoinHandle<()>>,
    /// What there is to choose from, counted while the owner of the Space looks at it.
    pub counts: Option<Counts>,
}

impl Live {
    pub fn new(id: Uuid, reader: Arc<Reader>, code: CodePlace) -> Self {
        Self {
            id,
            reader,
            code,
            source: None,
            answer: None,
            listening: None,
            work: None,
            counts: None,
        }
    }

    pub fn is_working(&self) -> bool {
        self.work.as_ref().is_some_and(|work| !work.is_finished())
    }

    pub fn show_code(&self, code: String) {
        self.code.show(self.id, code);
    }
}

impl Drop for Live {
    fn drop(&mut self) {
        self.code.clear(self.id);
        for task in self.answer.iter().chain(&self.work) {
            task.abort();
        }
        if let Some(listening) = &self.listening {
            listening.abort();
        }
    }
}

/// Stops the work and waits until it wrote its last.
pub(super) async fn stop(state: &AppState, work: Option<JoinHandle<()>>) -> anyhow::Result<()> {
    let Some(work) = work else {
        return Ok(());
    };
    work.abort();
    tokio::time::timeout(LAST_STEP, work).await.ok();
    // A page may still be on its way into the database, and nobody writes beside it.
    state.store.wait_for_writers().await
}

impl Imports {
    /// Keeps the bot signed in, unless the copy ended while it connected.
    pub(super) async fn keep(&self, state: &AppState, new: Live) -> Result<(), Refusal> {
        let mut live = self.0.live.lock().await;
        let import = state.store.discord_import(new.id).await?;
        if import.is_none_or(|import| import.state.is_over()) {
            return Err(ENDED);
        }
        *live = Some(new);
        Ok(())
    }

    pub(super) async fn is_working(&self, id: Uuid) -> bool {
        let live = self.0.live.lock().await;
        live.as_ref().is_some_and(|l| l.id == id && l.is_working())
    }

    /// Lets the work go and says that the copy is paused, in one step for whoever starts it again.
    pub(super) async fn rest(
        &self,
        state: &AppState,
        id: Uuid,
        why: &Problem,
    ) -> anyhow::Result<()> {
        let mut live = self.0.live.lock().await;
        if let Some(live) = live.as_mut().filter(|live| live.id == id) {
            live.work = None;
        }
        let store = &state.store;
        store
            .pause_discord_import(id, Some(why.kept()))
            .await
            .map(drop)
    }

    /// Stops at once and writes nothing down, as a process that dies does.
    pub async fn halt(&self) {
        *self.0.live.lock().await = None;
    }

    /// Ends the copy, and is done once nothing more is written for it. A removal waits as well.
    pub(super) async fn finish(
        &self,
        state: &AppState,
        id: Uuid,
        (end, why): (ImportState, Option<&Problem>),
    ) -> anyhow::Result<()> {
        let _stopping = self.0.stopping.lock().await;
        // First, and without waiting for anybody: whoever is just connecting for it looks here.
        state
            .store
            .end_discord_import(id, end, why.map(Problem::kept), None)
            .await?;
        self.0.cancelled.notify_waiters();
        let work = self.forget(id).await;
        stop(state, work).await
    }

    /// Signs the bot out, and hands over the work that may still be at its last step.
    pub(super) async fn forget(&self, id: Uuid) -> Option<JoinHandle<()>> {
        let mut live = self.0.live.lock().await;
        let mut gone = live.take_if(|live| live.id == id)?;
        let work = gone.work.take();
        if let Some(work) = &work {
            work.abort();
        }
        work
    }
}
