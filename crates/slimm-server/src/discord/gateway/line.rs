// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A session's numbered frames: those kept for a bot that comes back, and those on their way
//! to the connection it has. Both are counted in bytes, see `ledger`.

use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use serde_json::{Value, json};
use slimm_discord::gateway::{Close, Frame};
use tokio::sync::{mpsc, oneshot};

use super::ledger::{Held, Kept, Share};

/// How much is kept to be sent again. Past either, a bot has to start over.
const KEPT_FRAMES: usize = 1000;
const KEPT_BYTES: usize = 8 * 1024 * 1024;
/// More than ever waits at once: everything kept, and a burst on top.
const LINE: usize = KEPT_FRAMES + 512;
const WAITING_BYTES: usize = 2 * KEPT_BYTES;

/// What a session tells the socket it is attached to.
pub(super) enum Out {
    Frame(Held),
    /// Answered once every frame before it is on the connection.
    Reached(oneshot::Sender<()>),
    /// Ends the connection for good.
    Close(Close),
    /// The bot is to connect again and, as this session is over, to start afresh.
    Restart,
}

/// The way to one connection, and the bytes that wait on it.
struct Way {
    out: mpsc::Sender<Out>,
    waiting: Arc<AtomicUsize>,
}

impl Way {
    /// False for a connection too slow to take it.
    fn send(&self, text: &Arc<str>, share: &Arc<Share>) -> bool {
        let waiting = self.waiting.load(Ordering::Relaxed);
        // One frame may always be on its way, however large it is.
        let is_full =
            waiting > 0 && (waiting + text.len() > WAITING_BYTES || share.is_full(text.len()));
        !is_full && self.put(text, share)
    }

    fn put(&self, text: &Arc<str>, share: &Arc<Share>) -> bool {
        let frame = Held::new(text.clone(), &self.waiting, share);
        self.out.try_send(Out::Frame(frame)).is_ok()
    }
}

/// Numbered frames on their way out.
pub(super) struct Line {
    seq: u64,
    kept: Arc<Kept>,
    share: Arc<Share>,
    way: Option<Way>,
}

pub(super) fn line() -> (mpsc::Sender<Out>, mpsc::Receiver<Out>) {
    mpsc::channel(LINE)
}

impl Line {
    pub(super) fn new(share: Arc<Share>) -> Self {
        Self {
            seq: 0,
            kept: share.keeper(),
            share,
            way: None,
        }
    }

    pub(super) fn push(&mut self, name: &str, data: Value) -> anyhow::Result<()> {
        self.seq += 1;
        let text: Arc<str> = serde_json::to_string(&Frame::event(name, self.seq, data))?.into();
        let frame = Held::new(text.clone(), &self.kept.bytes, &self.share);
        {
            let mut queue = self.kept.queue();
            queue.frames.push_back((self.seq, frame));
            while queue.is_shown
                && (queue.frames.len() > KEPT_FRAMES
                    || self.kept.bytes.load(Ordering::Relaxed) > KEPT_BYTES)
            {
                queue.frames.pop_front();
            }
        }
        self.share.relieve();
        // The bot resumes on another connection.
        if self
            .way
            .as_ref()
            .is_some_and(|way| !way.send(&text, &self.share))
        {
            self.way = None;
        }
        Ok(())
    }

    /// The number of the last frame.
    pub(super) fn seq(&self) -> u64 {
        self.seq
    }

    /// Sends again what the bot has not seen, and that this was all of it.
    /// False when some of it is no longer kept.
    pub(super) fn attach(&mut self, out: mpsc::Sender<Out>, before: Option<u64>) -> bool {
        let seen = before.unwrap_or(0);
        let mut queue = self.kept.queue();
        let oldest = queue.frames.front().map_or(self.seq + 1, |(seq, _)| *seq);
        if seen > self.seq || seen + 1 < oldest {
            return false;
        }
        let way = Way {
            out,
            waiting: Arc::default(),
        };
        // What a session begins with always goes out, whatever the others hold.
        let is_first = !queue.is_shown;
        let mut missed = queue.frames.iter().filter(|(seq, _)| *seq > seen);
        if !missed.all(|(_, frame)| match is_first {
            true => way.put(&frame.text, &self.share),
            false => way.send(&frame.text, &self.share),
        }) {
            return false;
        }
        queue.is_shown = true;
        drop(queue);
        if before.is_some() {
            // Numbered like the last event: it is none of its own, and some libraries want a number.
            let resumed = Frame::event("RESUMED", self.seq, json!({"_trace": []}));
            let Ok(resumed) = serde_json::to_string(&resumed) else {
                return false;
            };
            if !way.send(&resumed.into(), &self.share) {
                return false;
            }
        }
        self.way = Some(way);
        true
    }

    /// Has the connection say when it wrote all that waits on it. Without one, or with one that
    /// does not keep up, `asked` is dropped, which is an answer too.
    pub(super) fn when_reached(&self, asked: oneshot::Sender<()>) {
        if let Some(way) = &self.way
            && way.out.capacity() > KEPT_FRAMES
        {
            let _ = way.out.try_send(Out::Reached(asked));
        }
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
    use uuid::Uuid;

    use super::super::ledger::{HELD_BY_ONE, HELD_IN_ALL, Ledger};
    use super::*;
    use crate::ids::UserId;

    const MIB: usize = 1024 * 1024;

    fn held() -> Line {
        of_bot(&Arc::default(), 1)
    }

    fn of_bot(ledger: &Arc<Ledger>, bot: u128) -> Line {
        Line::new(ledger.share_of(UserId(Uuid::from_u128(bot))))
    }

    /// A line whose first connection came and went.
    fn left_alone(ledger: &Arc<Ledger>, bot: u128) -> Line {
        let mut line = of_bot(ledger, bot);
        assert!(line.attach(super::line().0, None));
        line
    }

    fn fill(line: &mut Line, mib: usize) {
        for _ in 0..mib {
            line.push("E", json!("x".repeat(MIB))).unwrap();
        }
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
        let mut held = left_alone(&Arc::default(), 1);
        for n in 0..KEPT_FRAMES + 2 {
            held.push("E", json!(n)).unwrap();
        }
        assert!(!held.attach(line().0, Some(1)));
        assert!(held.attach(line().0, Some(2)));
        assert!(!held.attach(line().0, Some(held.seq + 1)));
    }

    #[test]
    fn no_more_than_eight_mib_are_kept() {
        let mut held = left_alone(&Arc::default(), 1);
        for _ in 0..12 {
            fill(&mut held, 1);
            assert!(held.kept.bytes.load(Ordering::Relaxed) <= KEPT_BYTES);
        }
        let kept = held.kept.queue().frames.len();
        assert_eq!(kept, 7, "each is a little over one MiB");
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
    fn a_bot_has_a_share_and_gives_it_back() {
        let ledger = Arc::<Ledger>::default();
        let mut all: Vec<Line> = (0..16).map(|_| left_alone(&ledger, 1)).collect();
        for held in &mut all {
            fill(held, 6);
            assert!(ledger.held() <= HELD_BY_ONE);
        }
        drop(all);
        assert_eq!(ledger.held(), 0);
    }

    /// Connections that never read count too: past the share they are let go.
    #[test]
    fn a_bots_connections_that_stop_reading_stay_within_its_share() {
        let ledger = Arc::<Ledger>::default();
        let mut all: Vec<Line> = (0..16).map(|_| of_bot(&ledger, 1)).collect();
        let mut unread = Vec::new();
        for held in &mut all {
            let (out, from) = line();
            assert!(held.attach(out, None));
            unread.push(from);
        }
        for held in &mut all {
            fill(held, 10);
        }
        assert!(all.iter().any(Line::is_alone));
        // One frame may be on its way to each, whatever the share says.
        assert!(ledger.held() <= HELD_BY_ONE + 17 * MIB);
    }

    #[test]
    fn a_bot_that_hoards_takes_nothing_from_another() {
        let ledger = Arc::<Ledger>::default();
        let mut quiet = left_alone(&ledger, 100);
        fill(&mut quiet, 2);
        let mut hoards: Vec<Line> = (0..40).map(|at| left_alone(&ledger, at / 8)).collect();
        for held in &mut hoards {
            fill(held, 7);
            assert!(ledger.held() <= HELD_IN_ALL);
        }
        assert_eq!(quiet.kept.queue().frames.len(), 2);
        assert!(quiet.attach(line().0, Some(0)), "it misses nothing");
    }

    /// Of several that hold more than an even part, only the one with the most loses anything.
    #[test]
    fn the_largest_holder_gives_way_first() {
        let ledger = Arc::<Ledger>::default();
        let hold = |bot: u128, frames: &[usize]| -> Vec<Line> {
            let sessions = frames.iter().map(|count| {
                let mut held = left_alone(&ledger, bot);
                fill(&mut held, *count);
                held
            });
            sessions.collect()
        };
        let kept = |lines: &[Line]| -> usize {
            let frames = lines.iter().map(|one| one.kept.queue().frames.len());
            frames.sum()
        };
        let most = hold(1, &[7, 7, 7, 7, 3]);
        let second = hold(2, &[7, 7, 7, 3]);
        let _others: Vec<_> = (3..6).map(|bot| hold(bot, &[7, 7, 6])).collect();
        let _last = hold(6, &[7, 3]);
        assert_eq!((kept(&most), kept(&second)), (31, 24));
        let _more = hold(6, &[5]);
        assert!(kept(&most) < 31);
        assert_eq!(kept(&second), 24);
    }

    /// Sessions that have not begun yet cannot give way, and that is not for a small bot to pay.
    #[test]
    fn a_small_holder_is_spared_when_nobody_else_can_give_way() {
        let ledger = Arc::<Ledger>::default();
        let mut quiet = left_alone(&ledger, 100);
        fill(&mut quiet, 2);
        let mut beginning: Vec<Line> = (0..5).map(|bot| of_bot(&ledger, bot)).collect();
        for held in &mut beginning {
            fill(held, 30);
        }
        assert!(ledger.held() > HELD_IN_ALL);
        assert_eq!(quiet.kept.queue().frames.len(), 2);
    }

    /// A session with its opening frames ready is not robbed of them before it could show them.
    #[test]
    fn a_session_begins_however_much_is_held() {
        let ledger = Arc::<Ledger>::default();
        let mut hoards: Vec<Line> = (0..40).map(|at| left_alone(&ledger, at / 8)).collect();
        for held in &mut hoards {
            fill(held, 7);
        }
        for bot in [0, 100] {
            let mut fresh = of_bot(&ledger, bot);
            fill(&mut fresh, 9);
            for held in &mut hoards {
                fill(held, 1);
            }
            let (out, mut from) = line();
            assert!(fresh.attach(out, None));
            assert_eq!(drain(&mut from), 9);
        }
    }
}
