// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Machine 3: a copier as a copy of one Space. It keeps every record, forces it to disk before it
//! says so, and writes into its databases only what the home called confirmed.

mod store;
mod words;

use crate::home::{AGAIN_EVERY, LARGE_LOST_AFTER, LOST_AFTER};
use crate::rules::{Rule, holds};
use crate::{
    Begin, Entry, Epoch, Heap, LogReply, Millis, Misfit, Moment, Numbers, Position, Record,
    SpaceId, Standing, Step, Stores, Tail, Walk,
};
use store::Upload;
pub use words::{CopyAct, CopyDisk, CopyEvent, CopyReach};

/// How often a copy puts into the store what is new.
pub const COPY_PUT_EVERY: Millis = 1_000;
/// So many bytes may wait for the disk of a copy.
pub const COPY_WAIT_LIMIT: u64 = 64 << 20;

struct Writing {
    n: u64,
    entries: Vec<Entry>,
    /// How far the run that counts is on disk once this is.
    reaches: Option<Position>,
}

enum Applying {
    State {
        n: u64,
        state: Box<Standing>,
    },
    Adopting {
        n: u64,
        chain: Box<crate::Chain>,
        /// The store that confirms has all of it alone.
        stored: bool,
    },
}

pub struct Copy {
    space: SpaceId,
    since: u64,
    stores: Stores,
    closed: Epoch,
    /// `standing` is the last run that counts, `opening` what came of the next one.
    walk: Walk,
    /// The records behind `applied`, or all of them.
    tail: Tail,
    /// The state that `tail` begins after; the databases may be further on already.
    base: Option<Standing>,
    applied: Option<Standing>,
    /// How far the databases may be, also if a step failed halfway.
    ordered: Option<Position>,
    safe: Option<Position>,
    /// What came and is not on its way to the disk yet.
    waiting: Vec<Entry>,
    waiting_bytes: u64,
    writing: Option<Writing>,
    applying: Option<Applying>,
    settled: Option<Position>,
    /// The home said that something is missing here which it does not have.
    lacks: bool,
    /// A gap was said, and nothing that follows came since.
    gap: bool,
    full_until: Option<Moment>,
    upload: Upload,
    numbers: Numbers,
}

impl Copy {
    /// From what lies on the disk, which may be nothing.
    pub fn recover(
        numbers: &Numbers,
        space: SpaceId,
        since: u64,
        stores: Stores,
        disk: CopyDisk,
    ) -> Self {
        let mut heap = Heap::default();
        let applied = disk.applied;
        applied
            .iter()
            .cloned()
            .for_each(|state| heap.add_state(state));
        disk.journal.into_iter().for_each(|entry| heap.add(entry));
        let mut copy = Self {
            space,
            since,
            stores,
            closed: disk.closed,
            walk: Walk::default(),
            tail: Tail::default(),
            base: None,
            ordered: applied.as_ref().map(|state| state.at),
            applied,
            safe: None,
            waiting: Vec::new(),
            waiting_bytes: 0,
            writing: None,
            applying: None,
            settled: None,
            lacks: false,
            gap: false,
            full_until: None,
            upload: Upload::default(),
            numbers: numbers.of_process(),
        };
        if let Some(chain) = heap.chain() {
            copy.stand_on(chain);
        }
        copy
    }

    fn stand_on(&mut self, chain: crate::Chain) {
        self.tail = Tail::of(chain.state, chain.path);
        self.base = chain.base;
        self.safe = Some(chain.standing.at);
        let settled = self.tail.entries().filter_map(|entry| entry.settled);
        self.settled = settled.max().max(self.settled);
        self.walk = Walk::from(Some(chain.standing));
    }

    pub fn reach(&self) -> CopyReach {
        CopyReach {
            safe: self.safe,
            applied: self.applied.as_ref().map(|state| state.at),
            highest_run: self.walk.last().map_or(0, |at| at.run),
        }
    }

    /// Whether the store has everything that is safe here.
    pub fn is_stored(&self) -> bool {
        self.tail.stored() >= self.safe
    }

    fn number(&mut self) -> u64 {
        self.numbers.take()
    }

    pub fn step(&mut self, now: Moment, event: CopyEvent) -> Vec<CopyAct> {
        let mut acts = Vec::new();
        // Also when nothing new comes: a step that failed has to be done again all the same.
        self.full_until.take_if(|until| now >= *until);
        match event {
            CopyEvent::Follow { since, stores } => {
                self.since = since;
                self.lacks |= self.safe.is_none();
                if holds(Rule::StoreNumber, stores.now != self.stores.now) {
                    self.tail.store_is_new();
                    self.upload = Upload::default();
                    // What is being put in place was read from the store before.
                    if let Some(Applying::Adopting { stored, .. }) = &mut self.applying {
                        *stored = false;
                    }
                }
                self.stores = stores;
            }
            CopyEvent::AskHead { since } if since == self.since => {
                self.gap = false;
                if let Some(state) = self.safe_state() {
                    let head = state.map(|it| it.head(self.space.clone(), since, None));
                    acts.push(CopyAct::Head(head));
                }
            }
            CopyEvent::AskHead { .. } => {}
            CopyEvent::Record { since, entry } if since == self.since => {
                self.record(entry, &mut acts);
            }
            CopyEvent::Record { .. } => {}
            CopyEvent::Saved(n) => self.saved(n, &mut acts),
            CopyEvent::Failed(n) => self.failed(now, n, &mut acts),
            CopyEvent::Closed(epoch) => self.closed = self.closed.max(epoch),
            CopyEvent::Store { n, says } => self.store_says(n, says, &mut acts),
            CopyEvent::Put { n, done } => self.put_ended(n, done, &mut acts),
            CopyEvent::Tick => {}
        }
        self.write(&mut acts);
        self.apply(&mut acts);
        self.tend_store(now, &mut acts);
        self.free(&mut acts);
        acts
    }

    fn safe_reply(&self) -> Option<CopyAct> {
        Some(CopyAct::Reply(LogReply::Safe {
            through: self.safe?,
            stored: self.tail.stored(),
            store: self.stores.now,
        }))
    }

    fn record(&mut self, entry: Entry, acts: &mut Vec<CopyAct>) {
        let epoch = entry.at.epoch;
        let held = self.walk.at().map_or(Epoch(0), |at| at.epoch);
        if holds(Rule::Fenced, epoch <= self.closed || epoch < held) {
            let epoch = Epoch(self.closed.0.saturating_add(1)).max(held);
            return acts.push(CopyAct::Reply(LogReply::Fenced { epoch, home: None }));
        }
        if matches!(self.applying, Some(Applying::Adopting { .. })) {
            return;
        }
        self.settled = self.settled.max(entry.settled);
        if entry.record == Record::Settled {
            if Some(entry.at) > self.walk.last() {
                self.lacks = true;
            } else {
                acts.extend(self.safe_reply());
            }
            return;
        }
        if self.waiting_bytes > COPY_WAIT_LIMIT || self.full_until.is_some() {
            self.gap = true;
            return acts.push(CopyAct::Reply(LogReply::Full));
        }
        let news = Some(entry.at) > self.walk.at();
        let is_start = matches!(entry.record, Record::Start { .. });
        let before = self.walk.standing.clone().filter(|_| is_start);
        if let Record::Start { after, .. } = &entry.record
            && news
            && let Err(misfit) = self.go_back(*after)
        {
            return self.refuse(misfit, acts);
        }
        match self.walk.take(&entry) {
            Ok(Step::Known) => return acts.extend(self.safe_reply()),
            Ok(Step::Waits) => {}
            Ok(Step::On) => self.tail.push(entry.clone()),
            Ok(Step::Began { after, before }) => self.tail.began(after, before, entry.clone()),
            Err(misfit) => {
                // This start was not taken, so what came before it is still what is here.
                if is_start {
                    self.walk.go_to(before);
                }
                return self.refuse(misfit, acts);
            }
        }
        self.gap = false;
        self.lacks = false;
        self.waiting_bytes = self.waiting_bytes.saturating_add(entry.room());
        self.waiting.push(entry);
    }

    fn refuse(&mut self, misfit: Misfit, acts: &mut Vec<CopyAct>) {
        if misfit == Misfit::Contradicts {
            return acts.push(CopyAct::Reply(LogReply::Broken { detail: None }));
        }
        if !self.gap {
            self.gap = true;
            let head = self.walk.last();
            acts.push(CopyAct::Reply(LogReply::Gap { head }));
        }
    }

    /// A run may go on after an earlier record, if that is not below what the databases show.
    fn go_back(&mut self, after: Option<Position>) -> Result<(), Misfit> {
        let Some(after) = after.filter(|after| self.walk.at() != Some(*after)) else {
            return Ok(());
        };
        // A step under way, or one that failed halfway, brings the databases further than their note says.
        let applied = self.applied.as_ref().map(|state| state.at);
        let halfway = holds(
            Rule::NotBelowOrdered,
            Some(after) >= applied && Some(after) < self.ordered,
        );
        if Some(after) < applied || halfway {
            // The home did not know how far this copy is. It has everything, but the way there is only in the store.
            self.lacks = true;
            self.walk.give_up_opening();
            return Err(Misfit::Missing);
        }
        let Some(state) = self.state_at(after) else {
            self.walk.give_up_opening();
            return Err(Misfit::Missing);
        };
        self.walk.go_to(Some(state));
        Ok(())
    }

    /// Whether the databases are exactly what their note says.
    fn is_clean(&self) -> bool {
        self.applying.is_none() && self.ordered == self.applied.as_ref().map(|state| state.at)
    }

    /// What is safe here, or `None` while that cannot be said: a run that began anew has replaced it, and is
    /// not on the disk yet. Less must not be said, for the home would take it for all there is.
    fn safe_state(&self) -> Option<Option<Standing>> {
        let standing = self.walk.standing.as_ref();
        let (Some(standing), Some(safe)) = (standing, self.safe) else {
            return Some(None);
        };
        if standing.at <= safe {
            return Some(Some(standing.clone()));
        }
        let kept = self.state_upto(safe);
        let is_all = kept.as_ref().is_some_and(|state| state.at == safe);
        (is_all || !holds(Rule::SaysAllOrWaits, true)).then_some(kept)
    }

    /// The state behind a record that is kept here.
    fn state_at(&self, at: Position) -> Option<Standing> {
        self.state_upto(at).filter(|state| state.at == at)
    }

    /// The last state that is kept here and not behind this record.
    fn state_upto(&self, at: Position) -> Option<Standing> {
        let mut heap = Heap::default();
        if let Begin::After(begin) = self.tail.begin() {
            heap.add_state(self.base.clone().filter(|state| state.at == begin)?);
        }
        let until = self.tail.entries().take_while(|entry| entry.at <= at);
        until.cloned().for_each(|entry| heap.add(entry));
        Some(heap.chain()?.standing)
    }

    fn write(&mut self, acts: &mut Vec<CopyAct>) {
        if self.writing.is_some() || self.waiting.is_empty() || self.full_until.is_some() {
            return;
        }
        self.waiting_bytes = 0;
        let n = self.number();
        let entries = std::mem::take(&mut self.waiting);
        if !holds(Rule::SyncBeforeSafe, true) {
            self.safe = self.walk.at();
            acts.extend(self.safe_reply());
        }
        self.writing = Some(Writing {
            n,
            entries: entries.clone(),
            reaches: self.walk.at(),
        });
        acts.push(CopyAct::Write { n, entries });
    }

    fn saved(&mut self, n: u64, acts: &mut Vec<CopyAct>) {
        if let Some(writing) = self.writing.take_if(|it| it.n == n) {
            if self.safe < writing.reaches {
                self.safe = writing.reaches;
                acts.extend(self.safe_reply());
            }
            return;
        }
        let is_it = |it: &mut Applying| match it {
            Applying::State { n: waits, .. } | Applying::Adopting { n: waits, .. } => *waits == n,
        };
        match self.applying.take_if(is_it) {
            Some(Applying::State { state, .. }) => self.applied = Some(*state),
            Some(Applying::Adopting { chain, stored, .. }) => self.adopted(*chain, stored, acts),
            None => {}
        }
    }

    /// The same records go to the disk once more, for nobody knows what became of the first try.
    fn failed(&mut self, now: Moment, n: u64, acts: &mut Vec<CopyAct>) {
        self.full_until = Some(now + AGAIN_EVERY);
        if let Some(writing) = self.writing.take_if(|it| it.n == n) {
            let bytes: u64 = writing.entries.iter().map(Entry::room).sum();
            self.waiting_bytes = self.waiting_bytes.saturating_add(bytes);
            let later = std::mem::replace(&mut self.waiting, writing.entries);
            self.waiting.extend(later);
            acts.push(CopyAct::Reply(LogReply::Full));
        }
        self.applying.take_if(|it| match it {
            Applying::State { n: waits, .. } | Applying::Adopting { n: waits, .. } => *waits == n,
        });
    }

    fn apply(&mut self, acts: &mut Vec<CopyAct>) {
        if self.applying.is_some() || self.full_until.is_some() {
            return;
        }
        let mut to = self.safe;
        if holds(Rule::SettledOnly, self.settled < to) {
            to = self.settled;
        }
        let applied = self.applied.as_ref().map(|state| state.at);
        let Some(last) = self
            .tail
            .behind(applied)
            .take_while(|entry| Some(entry.at) <= to)
            .last()
        else {
            return;
        };
        // A trial counts from the normal start behind it, and only once that one is safe and confirmed too.
        let to = self.state_at(last.at).map(|state| state.counting().at);
        let kept = self
            .tail
            .behind(applied)
            .take_while(|entry| Some(entry.at) <= to);
        let entries: Vec<Entry> = kept.cloned().collect();
        // Half a beginning is no state.
        let Some(state) = entries.last().and_then(|last| self.state_at(last.at)) else {
            return;
        };
        let (n, state) = (self.number(), Box::new(state));
        self.ordered = self.ordered.max(Some(state.at));
        self.applying = Some(Applying::State {
            n,
            state: state.clone(),
        });
        acts.push(CopyAct::Apply { n, entries, state });
    }

    /// The databases and the store have it, so the journal need not.
    fn free(&mut self, acts: &mut Vec<CopyAct>) {
        let applied = self.applied.as_ref().map(|state| state.at);
        // The tail must begin exactly where the databases stand, or nothing could be put together.
        if applied.is_some() && applied <= self.tail.stored() && self.applying.is_none() {
            let begin = self.tail.begin();
            if let Some(at) = applied.filter(|at| begin != Begin::After(*at)) {
                self.tail.drop_to(at);
                if self.tail.begin() != begin {
                    self.base = self.applied.clone();
                    acts.push(CopyAct::Drop(at));
                }
            }
        }
    }
}
