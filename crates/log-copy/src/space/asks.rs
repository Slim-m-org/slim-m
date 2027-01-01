// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the layer and the server ask of a run: hand a change over, wait for it, or go to sleep.

use std::io;
use std::sync::PoisonError;
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};

use log_core::{DbFile, Mark, Note, Position, SpaceEvent};

use super::{Space, State, end_process, room};
use crate::trace;

impl Space {
    /// The first commit of a new database is confirmed, and its writer does not know it yet.
    pub fn note_new(&self, file: &DbFile) -> io::Result<()> {
        room::once_there_is_room(|| {
            self.note(|runs| {
                runs.files.insert(file.clone());
                runs.gone.remove(file);
            })
        })
    }

    /// The next start trusts none of the files here.
    pub fn sync_failed(&self) {
        self.disk.has_failed();
    }

    /// Gives the change its number and sends it. Without a connection it is sent with the next one.
    pub fn hand_over(&self, event: SpaceEvent, bytes: Vec<u8>) -> Position {
        let mut state = self.lock();
        self.step_with(&mut state, event, bytes);
        state
            .machine
            .last_waiting()
            .unwrap_or_else(|| end_process("a change got no number"))
    }

    /// There is no time after which this gives up: a commit reported as failed could still arrive.
    pub fn wait(&self, at: Position) {
        let mut state = self.lock();
        while state.settled < Some(at) {
            state = self
                .news
                .wait(state)
                .unwrap_or_else(PoisonError::into_inner);
        }
    }

    /// [`Space::wait`], or less for a Space without a second place while its host may confirm alone.
    pub fn wait_for_commit(&self, at: Position) {
        let mut state = self.lock();
        while state.settled < Some(at) && !state.may_answer_alone() {
            // Time alone changes nothing for the better, so only news end this.
            let woken = self.news.wait(state);
            state = woken.unwrap_or_else(PoisonError::into_inner);
        }
    }

    /// Before a byte of a database or its log is changed.
    pub fn wait_to_write(&self) {
        if self.serves.load(Ordering::Acquire) {
            return;
        }
        let began = Instant::now();
        let waits = |_: &mut State| !self.serves.load(Ordering::Acquire);
        let woken = self.news.wait_while(self.lock(), waits);
        drop(woken.unwrap_or_else(PoisonError::into_inner));
        trace::took(began, || {
            "a write that waited for the note of the start".into()
        });
    }

    /// SQLite gives back its write lock and shows this to others. Ends the process if it is not what was handed over.
    pub fn unlocked(&self, file: DbFile, shown: Mark) {
        self.step(&mut self.lock(), SpaceEvent::Unlocked { file, shown });
    }

    /// Sends the notes that lie beside the databases, and says whether everything is safe in time.
    /// Nothing may be written any more after this.
    pub fn fall_asleep(&self, limit: Duration) -> bool {
        self.wait_to_write();
        let there = |note: &Note| self.root.join(note.name()).exists();
        let notes = Note::ALL.into_iter().filter(there).collect();
        let mut state = self.lock();
        self.step(&mut state, SpaceEvent::Sleep { notes });
        let waits = |state: &mut State| !state.asleep;
        let woken = self.news.wait_timeout_while(state, limit, waits);
        let (state, _) = woken.unwrap_or_else(PoisonError::into_inner);
        state.asleep
    }

    pub fn last_made(&self) -> Option<Position> {
        self.lock().machine.last_made()
    }

    /// No second place for a while: a server refuses what would change something before it begins.
    pub fn refuses(&self) -> bool {
        self.refuses.load(Ordering::Acquire) && !self.lock().may_answer_alone()
    }
}
