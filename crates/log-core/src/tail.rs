// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The end of a chain that somebody keeps because the store may lack it.

use std::collections::VecDeque;

use crate::{Entry, Position};

/// Where the kept part begins.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Begin {
    #[default]
    Nowhere,
    /// The first run goes on after nothing, so what follows needs nothing else.
    Root,
    After(Position),
}

#[derive(Debug, Clone, Default)]
pub struct Tail {
    begin: Begin,
    entries: VecDeque<Entry>,
    bytes: u64,
    stored: Option<Position>,
}

impl Tail {
    pub fn after(at: Option<Position>) -> Self {
        Self {
            begin: at.map_or(Begin::Nowhere, Begin::After),
            ..Self::default()
        }
    }

    /// What a chain is made of.
    pub fn of(state: Option<Position>, path: Vec<Entry>) -> Self {
        let mut tail = Self {
            begin: state.map_or(Begin::Root, Begin::After),
            ..Self::default()
        };
        path.into_iter().for_each(|entry| tail.push(entry));
        tail
    }

    pub fn begin(&self) -> Begin {
        self.begin
    }

    /// With the room that each record takes besides its bytes.
    pub fn bytes(&self) -> u64 {
        self.bytes
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    pub fn last(&self) -> Option<Position> {
        self.entries.back().map(|entry| entry.at)
    }

    pub fn entries(&self) -> impl DoubleEndedIterator<Item = &Entry> {
        self.entries.iter()
    }

    pub fn push(&mut self, entry: Entry) {
        self.bytes = self.bytes.saturating_add(entry.room());
        self.entries.push_back(entry);
    }

    /// A run goes on after an earlier record: what came behind that one is no part of the chain any more.
    pub fn began(&mut self, after: Option<Position>, before: Vec<Entry>, start: Entry) {
        if let Some(after) = after {
            if !self.follows(after) {
                *self = Self::after(Some(after));
            }
            while let Some(gone) = self.entries.pop_back_if(|entry| entry.at > after) {
                self.bytes = self.bytes.saturating_sub(gone.room());
            }
            self.stored = self.stored.map(|at| at.min(after));
            match self.begin {
                Begin::Nowhere => self.begin = Begin::After(after),
                Begin::After(at) if at > after => self.begin = Begin::After(after),
                _ => {}
            }
        } else {
            *self = Self {
                begin: Begin::Root,
                ..Self::default()
            };
        }
        for entry in before.into_iter().chain([start]) {
            self.push(entry);
        }
    }

    /// Whether what is kept goes on right after this record or holds it.
    pub fn follows(&self, at: Position) -> bool {
        let held = self.entries.binary_search_by_key(&at, |entry| entry.at);
        self.begin == Begin::After(at) || held.is_ok()
    }

    pub fn behind(&self, at: Option<Position>) -> impl Iterator<Item = &Entry> {
        self.entries.iter().filter(move |entry| Some(entry.at) > at)
    }

    pub fn stored(&self) -> Option<Position> {
        self.stored
    }

    /// The store has the chain up to there. Says whether that was news that fits.
    pub fn is_stored(&mut self, at: Position) -> bool {
        let news = self.follows(at) && self.stored < Some(at);
        if news {
            self.stored = Some(at);
        }
        news
    }

    /// Another store has nothing yet.
    pub fn store_is_new(&mut self) {
        self.stored = None;
    }

    /// Whether the store, together with what is kept here, has a chain from its beginning.
    pub fn has_beginning(&self) -> bool {
        self.begin == Begin::Root || self.stored.is_some()
    }

    /// Frees what lies up to `at`.
    pub fn drop_to(&mut self, at: Position) {
        if !self.follows(at) {
            return;
        }
        while let Some(gone) = self.entries.pop_front_if(|entry| entry.at <= at) {
            self.bytes = self.bytes.saturating_sub(gone.room());
        }
        self.begin = Begin::After(at);
        self.stored = self.stored.filter(|stored| *stored >= at);
    }
}
