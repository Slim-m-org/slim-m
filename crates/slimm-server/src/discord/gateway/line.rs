// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A session's numbered frames: those kept for a bot that comes back, and those on their way
//! to the connection it has. Both are counted in bytes, for one session and for all.

use std::collections::VecDeque;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use serde_json::{Value, json};
use slimm_discord::gateway::{Close, Frame};
use tokio::sync::mpsc;

/// How much is kept to be sent again. Past either, a bot has to start over.
const KEPT_FRAMES: usize = 1000;
const KEPT_BYTES: usize = 8 * 1024 * 1024;
/// More than ever waits at once: everything kept, and a burst on top.
const LINE: usize = KEPT_FRAMES + 512;
const WAITING_BYTES: usize = 2 * KEPT_BYTES;
/// What all sessions together may hold. Past it each keeps less of its own.
const HELD_IN_ALL: usize = 128 * 1024 * 1024;

/// What a session tells the socket it is attached to.
pub(super) enum Out {
    Frame(Held),
    /// Ends the connection for good.
    Close(Close),
    /// The bot is to connect again and, as this session is over, to start afresh.
    Restart,
}

/// A frame counted where it is held for as long as it is.
pub(super) struct Held {
    pub(super) text: Arc<str>,
    here: Arc<AtomicUsize>,
    in_all: Arc<AtomicUsize>,
}

impl Held {
    fn new(text: Arc<str>, here: &Arc<AtomicUsize>, in_all: &Arc<AtomicUsize>) -> Self {
        here.fetch_add(text.len(), Ordering::Relaxed);
        in_all.fetch_add(text.len(), Ordering::Relaxed);
        Self {
            text,
            here: here.clone(),
            in_all: in_all.clone(),
        }
    }
}

impl Drop for Held {
    fn drop(&mut self) {
        self.here.fetch_sub(self.text.len(), Ordering::Relaxed);
        self.in_all.fetch_sub(self.text.len(), Ordering::Relaxed);
    }
}

/// The way to one connection, and the bytes that wait on it.
struct Way {
    out: mpsc::Sender<Out>,
    waiting: Arc<AtomicUsize>,
}

impl Way {
    /// False for a connection too slow to take it.
    fn send(&self, text: &Arc<str>, in_all: &Arc<AtomicUsize>) -> bool {
        let waiting = self.waiting.load(Ordering::Relaxed);
        let is_full = waiting + text.len() > WAITING_BYTES
            || in_all.load(Ordering::Relaxed) + text.len() > HELD_IN_ALL;
        // One frame may always be on its way, however large it is.
        if is_full && waiting > 0 {
            return false;
        }
        let frame = Held::new(text.clone(), &self.waiting, in_all);
        self.out.try_send(Out::Frame(frame)).is_ok()
    }
}

/// Numbered frames on their way out.
pub(super) struct Line {
    seq: u64,
    kept: VecDeque<(u64, Held)>,
    kept_bytes: Arc<AtomicUsize>,
    in_all: Arc<AtomicUsize>,
    way: Option<Way>,
}

pub(super) fn line() -> (mpsc::Sender<Out>, mpsc::Receiver<Out>) {
    mpsc::channel(LINE)
}

impl Line {
    pub(super) fn new(in_all: Arc<AtomicUsize>) -> Self {
        Self {
            seq: 0,
            kept: VecDeque::new(),
            kept_bytes: Arc::default(),
            in_all,
            way: None,
        }
    }

    pub(super) fn push(&mut self, name: &str, data: Value) -> anyhow::Result<()> {
        self.seq += 1;
        let text: Arc<str> = serde_json::to_string(&Frame::event(name, self.seq, data))?.into();
        let frame = Held::new(text.clone(), &self.kept_bytes, &self.in_all);
        self.kept.push_back((self.seq, frame));
        while self.kept.len() > KEPT_FRAMES
            || self.kept_bytes.load(Ordering::Relaxed) > KEPT_BYTES
            || self.in_all.load(Ordering::Relaxed) > HELD_IN_ALL && !self.kept.is_empty()
        {
            self.kept.pop_front();
        }
        // The bot resumes on another connection.
        if self
            .way
            .as_ref()
            .is_some_and(|way| !way.send(&text, &self.in_all))
        {
            self.way = None;
        }
        Ok(())
    }

    /// Sends again what the bot has not seen, and that this was all of it.
    /// False when some of it is no longer kept.
    pub(super) fn attach(&mut self, out: mpsc::Sender<Out>, before: Option<u64>) -> bool {
        let seen = before.unwrap_or(0);
        let oldest = self.kept.front().map_or(self.seq + 1, |(seq, _)| *seq);
        if seen > self.seq || seen + 1 < oldest {
            return false;
        }
        let way = Way {
            out,
            waiting: Arc::default(),
        };
        let mut missed = self.kept.iter().filter(|(seq, _)| *seq > seen);
        if !missed.all(|(_, frame)| way.send(&frame.text, &self.in_all)) {
            return false;
        }
        if before.is_some() {
            // Numbered like the last event: it is none of its own, and some libraries want a number.
            let resumed = Frame::event("RESUMED", self.seq, json!({"_trace": []}));
            let Ok(resumed) = serde_json::to_string(&resumed) else {
                return false;
            };
            if !way.send(&resumed.into(), &self.in_all) {
                return false;
            }
        }
        self.way = Some(way);
        true
    }

    /// Says one last thing to the connection.
    pub(super) fn end(&mut self, last: Out) {
        if let Some(way) = self.way.take() {
            let _ = way.out.try_send(last);
        }
    }

    pub(super) fn is_alone(&self) -> bool {
        self.way.as_ref().is_none_or(|way| way.out.is_closed())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const MIB: usize = 1024 * 1024;

    fn held() -> Line {
        Line::new(Arc::default())
    }

    fn drain(from: &mut mpsc::Receiver<Out>) -> usize {
        std::iter::from_fn(|| from.try_recv().ok()).count()
    }

    #[test]
    fn a_returning_bot_gets_exactly_what_it_missed() {
        let mut held = held();
        for n in 0..5 {
            held.push("E", json!(n)).unwrap();
        }
        let (out, mut from) = line();
        assert!(held.attach(out, Some(3)));
        assert_eq!(
            drain(&mut from),
            3,
            "the two it missed, and that this was all"
        );
        held.push("E", json!(5)).unwrap();
        assert_eq!(drain(&mut from), 1);
    }

    #[test]
    fn what_is_no_longer_kept_cannot_be_resumed() {
        let mut held = held();
        for n in 0..KEPT_FRAMES + 2 {
            held.push("E", json!(n)).unwrap();
        }
        assert!(!held.attach(line().0, Some(1)));
        assert!(held.attach(line().0, Some(2)));
        assert!(!held.attach(line().0, Some(held.seq + 1)));
    }

    #[test]
    fn no_more_than_eight_mib_are_kept() {
        let mut held = held();
        for _ in 0..12 {
            held.push("E", json!("x".repeat(MIB))).unwrap();
            assert!(held.kept_bytes.load(Ordering::Relaxed) <= KEPT_BYTES);
        }
        assert_eq!(held.kept.len(), 7, "each is a little over one MiB");
        assert!(!held.attach(line().0, Some(4)));
        assert!(held.attach(line().0, Some(5)));
    }

    #[test]
    fn a_connection_that_stops_reading_is_let_go() {
        let mut held = held();
        let (out, _unread) = line();
        assert!(held.attach(out, None));
        for n in 0..=LINE {
            held.push("E", json!(n)).unwrap();
        }
        assert!(held.is_alone());
    }

    #[test]
    fn a_connection_that_stops_reading_large_frames_is_let_go_sooner() {
        let mut held = held();
        let (out, mut from) = line();
        assert!(held.attach(out, None));
        for _ in 0..12 {
            held.push("E", json!("x".repeat(MIB))).unwrap();
        }
        assert_eq!(drain(&mut from), 12);
        for _ in 0..17 {
            held.push("E", json!("x".repeat(MIB))).unwrap();
        }
        assert!(held.is_alone());
        assert!(drain(&mut from) <= WAITING_BYTES / MIB);
        // One that is larger than all of that still gets through to a connection that reads.
        let (out, _from) = line();
        assert!(held.attach(out, Some(held.seq)));
        assert_eq!(drain(&mut from), 0);
    }

    #[test]
    fn sessions_together_hold_a_limited_amount_and_give_it_back() {
        let in_all = Arc::<AtomicUsize>::default();
        let mut all: Vec<Line> = (0..20).map(|_| Line::new(in_all.clone())).collect();
        for held in &mut all {
            for _ in 0..8 {
                held.push("E", json!("x".repeat(MIB))).unwrap();
                assert!(in_all.load(Ordering::Relaxed) <= HELD_IN_ALL);
            }
        }
        drop(all);
        assert_eq!(in_all.load(Ordering::Relaxed), 0);
    }
}
