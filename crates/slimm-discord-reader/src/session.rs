// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A gateway session: where the line was cut, so that Discord can send what was missed.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use tokio::sync::{Notify, mpsc, oneshot};

use crate::source::Event;

/// Discord's own replay is not longer than this either.
const MOST_WAITING: usize = 50_000;

/// What Discord needs to go on with a session. `seq` is the last number that was dealt with.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Session {
    pub id: String,
    pub url: String,
    pub seq: u64,
}

/// What happened while nobody listened, as far as a gate still knows it.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Missed {
    /// Channels and threads in which anything happened, with the newest message where one came.
    pub channels: HashMap<u64, Option<u64>>,
    /// Channels, roles, emoji or members changed.
    pub is_server: bool,
}

#[derive(Debug, Clone)]
pub enum Heard {
    /// Everything between the last event and this one may be missing, or no more than `missed`.
    Fresh {
        session: Session,
        missed: Option<Missed>,
        /// What a gate says about writing; Discord itself says nothing.
        may_write: Option<bool>,
    },
    /// A gate does not let this Space in at the moment.
    Shut,
    /// One number of the session, with its event when that is about this server, and when it
    /// came: nobody knows when for what Discord sends again after a cut.
    Said(u64, Option<Arc<Event>>, Option<Instant>),
}

/// Every event of the session in order. Nothing is dropped: who falls too far behind makes the
/// line hang up, and Discord sends the rest again when it resumes.
pub struct Line {
    heard: mpsc::UnboundedReceiver<Heard>,
    waiting: Arc<AtomicUsize>,
    stored: Arc<AtomicU64>,
}

pub(crate) struct Ear {
    heard: mpsc::UnboundedSender<Heard>,
    waiting: Arc<AtomicUsize>,
    stored: Arc<AtomicU64>,
}

/// While a new session is read up to, everything received counts as stored: a crash before the
/// end begins that reading anew.
const READING: u64 = u64::MAX;

/// The wish to close the live line in good order: it says how far it came first.
#[derive(Default)]
pub(crate) struct Farewell {
    wish: Mutex<Option<oneshot::Sender<()>>>,
    wished: Notify,
}

impl Farewell {
    /// Resolves once the other end has heard it.
    pub fn ask(&self) -> oneshot::Receiver<()> {
        let (said, is_said) = oneshot::channel();
        *self.wish.lock().expect("nothing panics under this lock") = Some(said);
        self.wished.notify_one();
        is_said
    }

    pub async fn asked(&self) -> oneshot::Sender<()> {
        loop {
            self.wished.notified().await;
            let mut wish = self.wish.lock().expect("nothing panics under this lock");
            if let Some(said) = wish.take() {
                return said;
            }
        }
    }
}

pub(crate) fn line(resume: Option<&Session>) -> (Ear, Line) {
    let (sender, receiver) = mpsc::unbounded_channel();
    let waiting = Arc::new(AtomicUsize::new(0));
    let stored = Arc::new(AtomicU64::new(
        resume.map_or(READING, |session| session.seq),
    ));
    let ear = Ear {
        heard: sender,
        waiting: waiting.clone(),
        stored: stored.clone(),
    };
    let line = Line {
        heard: receiver,
        waiting,
        stored,
    };
    (ear, line)
}

impl Line {
    /// The next one, or `None` when the bot's token is refused for good.
    pub async fn next(&mut self) -> Option<Heard> {
        let heard = self.heard.recv().await;
        self.waiting
            .fetch_sub(usize::from(heard.is_some()), Ordering::Relaxed);
        heard
    }

    pub fn try_next(&mut self) -> Option<Heard> {
        let heard = self.heard.try_recv().ok();
        self.waiting
            .fetch_sub(usize::from(heard.is_some()), Ordering::Relaxed);
        heard
    }

    pub fn waiting(&self) -> usize {
        self.waiting.load(Ordering::Relaxed)
    }

    /// Everything up to this number is written down, so a gate may forget it.
    pub fn has_stored(&self, seq: u64) {
        self.stored.store(seq, Ordering::Relaxed);
    }
}

impl Ear {
    /// How far this side came for good, given the last number that arrived.
    pub fn stored(&self, received: u64) -> u64 {
        self.stored.load(Ordering::Relaxed).min(received)
    }

    pub fn tell(&self, heard: Heard) {
        if matches!(heard, Heard::Fresh { .. }) {
            self.stored.store(READING, Ordering::Relaxed);
        }
        self.waiting.fetch_add(1, Ordering::Relaxed);
        let _ = self.heard.send(heard);
    }

    pub fn is_full(&self) -> bool {
        self.waiting.load(Ordering::Relaxed) > MOST_WAITING
    }

    pub fn has_room(&self) -> bool {
        self.waiting.load(Ordering::Relaxed) < MOST_WAITING / 2
    }
}
