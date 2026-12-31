// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What is in memory of the copy that is not over: the bot that is signed in and whoever works.
//!
//! The lock on it is never held while Discord is asked, so that stopping waits for nobody. Those
//! who sign the bot in take turns by a lock of their own, and look whether the copy is over
//! before they keep it.

use std::sync::Arc;
use std::time::Duration;

use slimm_discord_reader::{Reader, Source};
use tokio::sync::oneshot;
use tokio::task::{AbortHandle, JoinHandle};
use uuid::Uuid;

use super::code::CodePlace;
use super::counts::Counts;
use super::problem::Problem;
use super::slack::{self, Pages};
use super::{Imports, Refusal};
use crate::state::AppState;
use crate::store::discord_import::ImportState;

pub(super) const ENDED: Refusal = Refusal::Conflict("the copy has ended");
/// Something that is stopped ends at its next step, which is a write at most.
const LAST_STEP: Duration = Duration::from_secs(10);

pub(super) struct Live {
    pub id: Uuid,
    /// None for a copy that is made of a file.
    pub reader: Option<Arc<Reader>>,
    code: CodePlace,
    pub source: Option<Arc<dyn Source>>,
    /// How far the file is read.
    pub pages: Option<Pages>,
    /// Waits for the server's owner to answer the code, or reads the file, and writes down what came of it.
    pub answer: Option<JoinHandle<()>>,
    /// Hears of the agreement's end; dropping all this stops it.
    pub listening: Option<AbortHandle>,
    pub work: Option<JoinHandle<()>>,
    /// What there is to choose from, counted while the owner of the Space looks at it.
    pub counts: Option<Counts>,
}

impl Live {
    pub fn new(id: Uuid, reader: Option<Arc<Reader>>, code: CodePlace) -> Self {
        Self {
            id,
            reader,
            code,
            source: None,
            pages: None,
            answer: None,
            listening: None,
            work: None,
            counts: None,
        }
    }

    pub fn is_of(&self, reader: &Arc<Reader>) -> bool {
        let own = self.reader.as_ref();
        own.is_some_and(|own| Arc::ptr_eq(own, reader))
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

/// Waits until work that was let go has written its last.
async fn wait_for(state: &AppState, work: Option<JoinHandle<()>>) {
    let Some(work) = work else {
        return;
    };
    work.abort();
    work.await.ok();
    // A page may still be on its way into the database, and nobody writes beside it.
    while let Err(err) = state.store.wait_for_writers().await {
        tracing::warn!(error = %err, "it is not known yet whether a stopped Discord import wrote its last");
        tokio::time::sleep(LAST_STEP).await;
    }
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

    pub(in crate::discord) async fn is_working(&self, id: Uuid) -> bool {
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
        if store.pause_discord_import(id, Some(why.kept())).await? {
            super::tell::owner(state, id);
        }
        Ok(())
    }

    /// Stops at once and writes nothing down, as a process that dies does.
    pub async fn halt(&self) {
        *self.0.live.lock().await = None;
    }

    /// Ends the copy because of something that happened, whoever began it.
    pub(super) async fn finish(
        &self,
        state: &AppState,
        id: Uuid,
        end: (ImportState, Option<Problem>),
    ) -> Result<(), Refusal> {
        let itself = Self(self.0.clone(), None);
        itself.finish_as_asked(state, id, end).await
    }

    /// Ends the copy, and is done once nothing more is written for it, or it is clear that this
    /// takes longer: a removal and the next start wait for it as well. Goes on whoever stops
    /// waiting, because a copy that is over must not have a bot signed in.
    pub(super) async fn finish_as_asked(
        &self,
        state: &AppState,
        id: Uuid,
        (end, why): (ImportState, Option<Problem>),
    ) -> Result<(), Refusal> {
        let (imports, state) = (self.clone(), state.clone());
        let (ended, is_ended) = oneshot::channel();
        let stopped = crate::sleep::work::spawn("discord_import", async move {
            let _stopping = imports.0.stopping.lock().await;
            // First, and without waiting for anybody: whoever is just connecting for it looks here.
            let store = &state.store;
            let why = why.as_ref().map(Problem::kept);
            let written = match imports.turn_to_write(&state).await {
                Ok(turn) => {
                    let ended = store.end_discord_import_in(turn, id, (end, why, None));
                    ended.await.map_err(Refusal::from)
                }
                Err(refused) => Err(refused),
            };
            let is_written = written.is_ok();
            // The line to Discord and the work both hear of an end, and only one of them ends it.
            if matches!(written, Ok(true)) {
                super::tell::owner(&state, id);
            }
            ended.send(written.map(drop)).ok();
            if is_written {
                imports.0.cancelled.notify_waiters();
                let work = imports.forget(id).await;
                wait_for(&state, work).await;
                slack::tidy(&state).await;
                super::erase::forget_owners(&state).await;
            }
        });
        is_ended.await.map_err(anyhow::Error::from)??;
        tokio::time::timeout(LAST_STEP, stopped).await.ok();
        Ok(())
    }

    /// Says that a running copy is paused and lets its work go, in one step for whoever starts it
    /// again. False when something else stopped it before, whose reason stays.
    pub(super) async fn put_down(&self, state: &AppState, id: Uuid) -> Result<bool, Refusal> {
        // Held until the work wrote its last, because the next one must not walk beside it.
        let _stopping = self.0.stopping.lock().await;
        let work = {
            let mut live = self.0.live.lock().await;
            let turn = self.turn_to_write(state).await?;
            if !state.store.pause_discord_import_in(turn, id, None).await? {
                return Ok(false);
            }
            super::tell::open_apps(state);
            let live = live.as_mut().filter(|live| live.id == id);
            live.and_then(|live| live.work.take())
        };
        wait_for(state, work).await;
        Ok(true)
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
