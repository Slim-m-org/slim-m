// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Records in order: what somebody holds, and whether the next record follows from it.

use std::collections::BTreeMap;

use crate::rules::{Rule, holds};
use crate::{
    DbFile, Epoch, Head, LogFrame, Mark, Note, PART_LIMIT, Position, Record, Run, ServerVersion,
    SpaceId, TrialHead,
};

/// No run brings more records before its `start`. A Space has far fewer files.
const MOST_BEFORE_START: usize = 10_000;

/// One record without its bytes, which stay with whoever keeps them under this position.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub at: Position,
    pub record: Record,
    pub len: u64,
    pub settled: Option<Position>,
}

/// What a record without bytes takes in memory and at the front of a segment, at the most.
const EACH: u64 = 1 << 10;

impl Entry {
    /// What it counts wherever something has a limit, or very many without bytes would have none.
    pub fn room(&self) -> u64 {
        self.len.saturating_add(EACH)
    }
}

/// Does not follow from what is there.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Misfit {
    /// Something in between is missing.
    Missing,
    /// It speaks of another state than the one that is here.
    Contradicts,
}

/// Puts the parts of a record together again. Whoever keeps the bytes writes each part at its `offset`.
#[derive(Debug, Clone, Default)]
pub struct Parts {
    open: Option<(Position, u64)>,
}

impl Parts {
    /// The whole record with its last part, `None` before.
    pub fn take(&mut self, frame: &LogFrame) -> Result<Option<Entry>, Misfit> {
        let expected = match self.open.take() {
            _ if frame.offset == 0 => 0,
            Some((at, end)) if at == frame.at => end,
            _ => return Err(Misfit::Missing),
        };
        if frame.offset != expected || frame.len > PART_LIMIT || (frame.more && frame.len == 0) {
            return Err(Misfit::Missing);
        }
        let len = expected
            .checked_add(frame.len.into())
            .ok_or(Misfit::Missing)?;
        if holds(Rule::WholeRecords, frame.more) {
            self.open = Some((frame.at, len));
            return Ok(None);
        }
        Ok(Some(Entry {
            at: frame.at,
            record: frame.record.clone(),
            len,
            settled: frame.settled,
        }))
    }
}

/// The state of a Space behind one record.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Standing {
    pub at: Position,
    pub files: BTreeMap<DbFile, Mark>,
    /// Missing when only a [`Head`] is known.
    pub version: Option<ServerVersion>,
    /// Notes since the last `start`, each with the record that holds it.
    pub notes: BTreeMap<Note, Position>,
    /// Databases that were deleted since the last `start`, each with its `gone` record. An older
    /// folder at home may still have them.
    pub gone: BTreeMap<DbFile, Position>,
    pub before_trial: Option<Box<Standing>>,
}

impl Standing {
    pub fn of(head: &Head) -> Self {
        let bare = |at, files: &BTreeMap<_, _>, gone: &BTreeMap<_, _>| Self {
            at,
            files: files.clone(),
            version: None,
            notes: BTreeMap::new(),
            gone: gone.clone(),
            before_trial: None,
        };
        let counts = bare(head.head, &head.files, &head.gone);
        let Some(trial) = &head.trial else {
            return counts;
        };
        Self {
            version: Some(trial.version.clone()),
            before_trial: Some(Box::new(counts)),
            ..bare(trial.head, &trial.files, &trial.gone)
        }
    }

    pub fn head(&self, space: SpaceId, since: u64, snapshot: Option<Position>) -> Head {
        let counts = self.before_trial.as_deref().unwrap_or(self);
        let version = self.version.clone();
        let trial = version.filter(|_| self.before_trial.is_some());
        Head {
            space,
            since,
            head: counts.at,
            highest_run: self.at.run,
            files: counts.files.clone(),
            gone: counts.gone.clone(),
            snapshot,
            trial: trial.map(|version| TrialHead {
                head: self.at,
                version,
                files: self.files.clone(),
                gone: self.gone.clone(),
            }),
        }
    }

    /// The state that counts: an unproven trial does not.
    pub fn counting(&self) -> &Self {
        match &self.before_trial {
            Some(before) if holds(Rule::TrialGoesBack, true) => before,
            _ => self,
        }
    }

    fn change(&mut self, record: &Record, at: Position) -> Result<(), Misfit> {
        match record {
            Record::Commit {
                file,
                before,
                after,
            } => {
                let fits = self.files.get(file) == Some(before);
                if holds(Rule::NoHoles, !fits) {
                    return Err(Misfit::Contradicts);
                }
                self.files.insert(file.clone(), after.clone());
            }
            Record::Base { file, after, .. } => {
                self.gone.remove(file);
                self.files.insert(file.clone(), after.clone());
            }
            Record::Gone { file } if file.is_main() => return Err(Misfit::Contradicts),
            Record::Gone { file } => {
                self.files.remove(file);
                self.gone.insert(file.clone(), at);
            }
            Record::Note { note } => {
                self.notes.insert(*note, at);
            }
            Record::Start { .. } | Record::Settled => return Err(Misfit::Contradicts),
        }
        self.at = at;
        Ok(())
    }
}

/// What a record did.
#[derive(Debug, PartialEq, Eq)]
pub enum Step {
    /// It was there already.
    Known,
    /// It waits for the `start` of its run.
    Waits,
    On,
    /// A run began after this record, or after nothing; these came before its `start`.
    Began {
        after: Option<Position>,
        before: Vec<Entry>,
    },
}

/// Somebody's end of the log, and the run that is being brought.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Walk {
    pub standing: Option<Standing>,
    run: Option<(Epoch, Run)>,
    opening: Vec<Entry>,
}

impl Walk {
    pub fn from(standing: Option<Standing>) -> Self {
        Self {
            standing,
            ..Self::default()
        }
    }

    pub fn at(&self) -> Option<Position> {
        self.standing.as_ref().map(|standing| standing.at)
    }

    /// What came of a run whose `start` is still missing.
    pub fn opening(&self) -> &[Entry] {
        &self.opening
    }

    /// The last record that was taken, also of a run that is only being brought.
    pub fn last(&self) -> Option<Position> {
        self.opening.last().map(|entry| entry.at).or(self.at())
    }

    pub fn take(&mut self, entry: &Entry) -> Result<Step, Misfit> {
        let at = entry.at;
        if let Some(standing) = &mut self.standing {
            if at <= standing.at {
                return Ok(Step::Known);
            }
            if at.in_run() == standing.at.in_run() {
                if holds(Rule::NoHoles, Some(at) != standing.at.next()) {
                    return Err(Misfit::Missing);
                }
                standing.change(&entry.record, at)?;
                return Ok(Step::On);
            }
        }
        if self.run.is_none_or(|run| run < at.in_run()) {
            // Were it remembered, the runs before it would count as known, and nobody could bring them.
            if at.k > 0 {
                return Err(Misfit::Missing);
            }
            self.run = Some(at.in_run());
            self.opening.clear();
        }
        let here = self.opening.len() as u64;
        if self.run != Some(at.in_run()) || at.k < here {
            return Ok(Step::Known);
        }
        if let Record::Start { .. } = entry.record {
            if holds(Rule::WholeRun, at.k != here) {
                return Err(Misfit::Missing);
            }
            return self.begin(entry);
        }
        if at.k > here || self.opening.len() >= MOST_BEFORE_START {
            return Err(Misfit::Missing);
        }
        if entry.record == Record::Settled {
            return Err(Misfit::Contradicts);
        }
        self.opening.push(entry.clone());
        Ok(Step::Waits)
    }

    fn begin(&mut self, entry: &Entry) -> Result<Step, Misfit> {
        let Record::Start {
            after,
            files,
            version,
            trial,
        } = &entry.record
        else {
            return Err(Misfit::Contradicts);
        };
        let mut standing = self.state_after(*after, *trial)?;
        for before in &self.opening {
            standing.change(&before.record, before.at)?;
        }
        standing.at = entry.at;
        standing.version = Some(version.clone());
        if holds(Rule::WholeRun, standing.files != *files) {
            return Err(Misfit::Contradicts);
        }
        self.standing = Some(standing);
        Ok(Step::Began {
            after: *after,
            before: std::mem::take(&mut self.opening),
        })
    }

    fn state_after(&self, after: Option<Position>, trial: bool) -> Result<Standing, Misfit> {
        let Some(after) = after else {
            if trial {
                return Err(Misfit::Contradicts);
            }
            return Ok(Standing {
                at: Position {
                    epoch: Epoch(0),
                    run: 0,
                    k: 0,
                },
                files: BTreeMap::new(),
                version: None,
                notes: BTreeMap::new(),
                gone: BTreeMap::new(),
                before_trial: None,
            });
        };
        let here = self.standing.as_ref().ok_or(Misfit::Missing)?;
        if here.at != after {
            return Err(Misfit::Missing);
        }
        let mut state = here.clone();
        state.before_trial = trial.then(|| {
            let first = state.before_trial.take();
            first.unwrap_or_else(|| Box::new(state.clone()))
        });
        state.notes.clear();
        state.gone.clear();
        Ok(state)
    }

    /// Another state takes the place of the present one; what came of a new run stays.
    pub fn go_to(&mut self, standing: Option<Standing>) {
        self.standing = standing;
    }

    /// Forgets a run that cannot be brought from here.
    pub fn give_up_opening(&mut self) {
        self.opening.clear();
        self.run = None;
    }
}
