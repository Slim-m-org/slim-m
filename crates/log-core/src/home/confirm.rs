// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What is confirmed: the one formula, who is asked for it, and what control may compare with.

use super::{Home, HomeAct, Phase, links::Link};
use crate::rules::{Rule, holds};
use crate::{Entry, OpenReply, Position, Record};

/// The note about who has everything that was confirmed, see [`HomeAct::NoteWho`].
#[derive(Debug, Clone, Copy)]
pub(super) struct Who {
    pub(super) store: bool,
    /// The number of the note that is being saved, and what it says.
    pub(super) saving: Option<(u64, bool)>,
}

impl Home {
    pub(super) fn rise(&mut self, to: Option<Position>) {
        self.confirmed = self.confirmed.max(to);
        let Some(to) = self.confirmed else { return };
        let said = self.links.values().filter_map(Link::standing);
        let mut known = self.walk.standing.iter().chain(said);
        // Whether an unknown run is a trial cannot be told, so it does not count yet.
        let run = known.find(|it| it.at.in_run() == to.in_run());
        let counts = run.map(|it| it.before_trial.as_ref().map_or(to, |before| before.at));
        self.counted = self.counted.max(counts);
        let changed = self.last_change(counts);
        self.changed = self.changed.max(changed);
    }

    /// The last commit up to there, also if its record was freed by now.
    fn last_change(&mut self, upto: Option<Position>) -> Option<Position> {
        let mut last = None;
        while let Some(at) = self.commits.pop_front_if(|at| Some(*at) <= upto) {
            last = Some(at);
        }
        last
    }

    /// Notes can be left out by the next run. A trial counts from the `start` of the proven run, but
    /// that run can end before anybody sees it, and then the own disk does not claim the trial.
    pub(super) fn went_on(&mut self, entry: &Entry) {
        let is_note = matches!(entry.record, Record::Note { .. });
        let standing = self.walk.standing.as_ref();
        let in_trial = standing.is_some_and(|it| it.before_trial.is_some());
        if !holds(Rule::FloorIsChange, is_note || in_trial) {
            self.commits.push_back(entry.at);
        }
    }

    /// What a run brings before its `start` was on the own disk already, and that run may still end
    /// before anybody sees it. What came behind `after` is no part of the chain any more.
    pub(super) fn began(&mut self, after: Option<Position>, start: Position) {
        self.commits.retain(|at| Some(*at) <= after);
        if !holds(Rule::FloorIsChange, true) {
            self.commits.push_back(start);
        }
    }

    /// The one formula. It never goes down.
    pub(super) fn confirm(&mut self, acts: &mut Vec<HomeAct>) {
        let mut covered = self.covered(acts);
        if let Phase::Bringing { run, start } = self.phase {
            let begun = start.is_some() && covered >= start;
            let inside = covered.is_some_and(|at| at.in_run() == run);
            if holds(Rule::ConfirmedAfterStart, inside && !begun)
                || holds(Rule::LeftOut, !inside && covered > self.confirmed)
            {
                covered = None;
            }
            if begun {
                self.phase = Phase::Level;
                self.knows = true;
                acts.push(HomeAct::ToSpace(OpenReply::Level));
            }
        }
        if covered > self.confirmed {
            self.rise(covered);
            acts.extend(self.safe_reply());
        }
    }

    /// How far the side that is noted has it, and what both have while the note changes.
    fn covered(&mut self, acts: &mut Vec<HomeAct>) -> Option<Position> {
        let (copies, store) = (self.by_copies(), self.by_store);
        if !holds(Rule::WhoHasAll, copies != store) {
            return copies.max(store);
        }
        if self.who.saving.is_some() {
            return copies.min(store);
        }
        let (named, other) = if self.who.store {
            (store, copies)
        } else {
            (copies, store)
        };
        // A copier that began anew has not heard everything yet, unless the new run has begun there.
        let start = match self.phase {
            Phase::Bringing { start, .. } => start,
            _ => None,
        };
        let sure = self.knows || (start.is_some() && other >= start);
        if other <= named.max(self.confirmed) || !sure {
            return named;
        }
        let (n, store) = (self.number(), !self.who.store);
        self.who.saving = Some((n, store));
        acts.push(HomeAct::NoteWho { n, store });
        named.min(other)
    }

    pub(super) fn by_copies(&self) -> Option<Position> {
        let counting = self.links.values().filter(|link| link.counts);
        let through: Vec<_> = counting.map(|link| link.through).collect();
        let (least, most) = (through.iter().min(), through.iter().max());
        let all = if holds(Rule::AllCopies, least != most) || least == most {
            least
        } else {
            most
        };
        all.copied().flatten()
    }
}
