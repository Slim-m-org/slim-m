// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Finds the state of a Space in any heap of records.

use std::collections::{BTreeMap, BTreeSet};

use crate::rules::{Rule, holds};
use crate::{Entry, Epoch, Position, Record, Run, Standing, Step, Walk};

/// Records and whole states from everywhere, in any order and any number of times.
#[derive(Debug, Clone, Default)]
pub struct Heap {
    entries: BTreeMap<Position, Entry>,
    states: BTreeMap<Position, Standing>,
    /// Two different contents were given for this position.
    pub torn: Option<Position>,
}

/// The state, and what it is made of in order: a whole state or nothing, then records.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Chain {
    /// May lie in a trial; [`Chain::counting`] leaves that away.
    pub standing: Standing,
    pub state: Option<Position>,
    /// That whole state.
    pub base: Option<Standing>,
    pub path: Vec<Entry>,
    /// Somebody was told that this is confirmed, and it lies beyond the end: something is missing.
    pub short_of: Option<Position>,
}

impl Chain {
    /// Whether everything up to this record is part of it.
    pub fn holds(&self, at: Position) -> bool {
        let on_path = self.path.binary_search_by_key(&at, |entry| entry.at);
        self.state == Some(at) || on_path.is_ok()
    }

    /// The chain without what an unproven trial wrote.
    pub fn counting(mut self) -> Self {
        let counting = self.standing.counting();
        if counting.at != self.standing.at {
            self.standing = counting.clone();
            self.path.retain(|entry| entry.at <= self.standing.at);
        }
        self
    }
}

/// A piece of one run, or a whole state and what follows it in its run.
struct Piece {
    state: Option<Position>,
    run: (Epoch, Run),
    /// Empty when `last` lies before `first`.
    first: u64,
    last: u64,
}

/// Runs grow along one chain, also from host to host. An old home that never heard of the new one
/// goes on counting beside it, so its runs may be higher and still not be later.
pub(crate) fn is_late(at: Position, epoch: Epoch, taken: Option<Position>) -> bool {
    let leads_there =
        |taken: Position| at.run < taken.run || (at.in_run() == taken.in_run() && at <= taken);
    at.epoch < epoch && !taken.is_some_and(leads_there)
}

impl Heap {
    pub fn add(&mut self, entry: Entry) {
        if entry.record == Record::Settled {
            return;
        }
        match self.entries.get_mut(&entry.at) {
            None => {
                self.entries.insert(entry.at, entry);
            }
            Some(here) if here.record != entry.record || here.len != entry.len => {
                self.torn = Some(entry.at);
            }
            Some(here) => here.settled = here.settled.max(entry.settled),
        }
    }

    /// A snapshot, or the databases of a copy.
    pub fn add_state(&mut self, state: Standing) {
        let other = self.states.get(&state.at);
        if other.is_some_and(|other| other.files != state.files) {
            self.torn = Some(state.at);
        }
        self.states.insert(state.at, state);
    }

    pub fn has(&self, at: Position) -> bool {
        self.entries.contains_key(&at) || self.has_state(at)
    }

    pub fn has_state(&self, at: Position) -> bool {
        self.states.contains_key(&at)
    }

    /// For a home and its copies: leaves out what a closed home still wrote after this one took over
    /// at `taken`. It is higher than that, and would win until the first `start` of `epoch` is there.
    pub fn leave_out_late(&mut self, epoch: Epoch, taken: Option<Position>) {
        let late = |at: &Position| is_late(*at, epoch, taken);
        let any = self.entries.keys().chain(self.states.keys()).any(late);
        if holds(Rule::LateRuns, any) {
            self.entries.retain(|at, _| !late(at));
            self.states.retain(|at, _| !late(at));
        }
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty() && self.states.is_empty()
    }

    /// The highest run anybody wrote for, also one that never counted.
    pub fn highest_run(&self) -> Run {
        let runs = self.entries.keys().chain(self.states.keys());
        runs.map(|at| at.run).max().unwrap_or(0)
    }

    /// The highest run that is whole and leads back to a beginning, as far as it goes.
    pub fn chain(&self) -> Option<Chain> {
        let mut runs: BTreeSet<_> = self.states.keys().map(|at| at.in_run()).collect();
        for entry in self.entries.values() {
            if let Record::Start { .. } = entry.record {
                runs.insert(entry.at.in_run());
            }
        }
        let mut found = runs.into_iter().rev().find_map(|run| self.lead_back(run))?;
        let settled = self
            .entries
            .values()
            .filter_map(|entry| entry.settled)
            .max();
        let end = found.standing.counting().at;
        let settled = settled.map(|at| self.last_change(at));
        found.short_of = settled.filter(|at| *at > end);
        Some(found)
    }

    /// The record itself, or the one before the notes that end with it: a later run may leave those out.
    fn last_change(&self, mut at: Position) -> Position {
        let is_note = |at: &Position| {
            let entry = self.entries.get(at);
            entry.is_some_and(|entry| matches!(entry.record, Record::Note { .. }))
        };
        while at.k > 0 && holds(Rule::FloorIsChange, is_note(&at)) {
            at.k -= 1;
        }
        at
    }

    fn lead_back(&self, run: (Epoch, Run)) -> Option<Chain> {
        let mut pieces = Vec::new();
        let mut next = Some((run, None));
        while let Some((run, end)) = next {
            let (piece, after) = self.piece(run, end)?;
            pieces.push(piece);
            // Backwards only, or made-up records could lead in a circle.
            next = match after {
                Some(after) if after.in_run() >= run => return None,
                after => after.map(|at| (at.in_run(), Some(at.k))),
            };
        }
        self.walk(pieces)
    }

    /// The part of a run up to `end`, or as far as it goes, and the record it goes on after.
    fn piece(&self, run: (Epoch, Run), end: Option<u64>) -> Option<(Piece, Option<Position>)> {
        let end_k = end.unwrap_or(u64::MAX);
        let all = place(run, 0)..=place(run, end_k);
        let state = self
            .states
            .range(all.clone())
            .next_back()
            .map(|(at, _)| *at);
        // Up to `must` everything has to be there, or the run does not count.
        let (first, must, after) = match state {
            Some(state) => (state.k.checked_add(1)?, state.k, None),
            None => {
                let (start, after) = self.entries.range(all).find_map(|(at, entry)| {
                    let Record::Start { after, .. } = &entry.record else {
                        return None;
                    };
                    Some((at.k, *after))
                })?;
                (0, start, after)
            }
        };
        let mut last = state.map(|state| state.k);
        if first <= end_k {
            let mut expected = first;
            for at in self.entries.range(place(run, first)..=place(run, end_k)) {
                if at.0.k != expected {
                    break;
                }
                last = Some(expected);
                expected = expected.saturating_add(1);
            }
        }
        let last = last?;
        if last < must || end.is_some_and(|end| last < end) {
            return None;
        }
        let piece = Piece {
            state,
            run,
            first,
            last,
        };
        Some((piece, after))
    }

    fn walk(&self, pieces: Vec<Piece>) -> Option<Chain> {
        let state = pieces.last()?.state;
        let base = state.and_then(|at| self.states.get(&at).cloned());
        let mut walk = Walk::from(base.clone());
        let mut path = Vec::new();
        for piece in pieces.into_iter().rev().filter(|it| it.first <= it.last) {
            let records = place(piece.run, piece.first)..=place(piece.run, piece.last);
            for (_, entry) in self.entries.range(records) {
                match walk.take(entry) {
                    Ok(Step::On | Step::Waits | Step::Began { .. }) => path.push(entry.clone()),
                    Ok(Step::Known) | Err(_) => return None,
                }
            }
        }
        Some(Chain {
            standing: walk.standing?,
            state,
            base,
            path,
            short_of: None,
        })
    }
}

fn place((epoch, run): (Epoch, Run), k: u64) -> Position {
    Position { epoch, run, k }
}
