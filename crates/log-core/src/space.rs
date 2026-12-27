// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Machine 1: one run of a Space, from its first word to the copier until its process ends.
//!
//! After [`SpaceAct::End`] the process ends and the machine is dropped; the next run is a new one.

mod words;

use std::collections::{BTreeMap, VecDeque};

use crate::rules::{Rule, holds};
use crate::{
    DbFile, FileAtHome, FilePlan, LogReply, Mark, Millis, Moment, Open, OpenReply, Position,
    Record, Trust, Version,
};
pub use words::{DiskStep, RunStart, SpaceAct, SpaceEvent, Why};

/// Without a second place for so long, new requests that change something are refused.
pub const REFUSE_AFTER: Millis = 2_000;
/// A `base` that is asked for waits no longer for a moment without an open request.
pub const REBASE_AFTER: Millis = 30_000;

enum State {
    Asking,
    Fetching {
        n: u64,
        step: u8,
        from: Position,
        files: BTreeMap<DbFile, Option<Mark>>,
    },
    Bringing {
        after: Option<Position>,
    },
    SavingLevel {
        n: u64,
    },
    Level,
    Ended,
}

pub struct Space {
    start: RunStart,
    state: State,
    connected: bool,
    next_k: u64,
    next_n: u64,
    /// Sent and not confirmed.
    held: VecDeque<(Position, Record)>,
    settled: Option<Position>,
    /// The state behind `settled`.
    safe: BTreeMap<DbFile, Mark>,
    /// The end of each log as it was handed over.
    handed: BTreeMap<DbFile, Mark>,
    no_place_since: Option<Moment>,
    refusing: bool,
    rebase_since: Option<Moment>,
    falling_asleep: bool,
}

impl Space {
    pub fn new(start: RunStart) -> Self {
        Self {
            start,
            state: State::Asking,
            connected: false,
            next_k: 0,
            next_n: 0,
            held: VecDeque::new(),
            settled: None,
            safe: BTreeMap::new(),
            handed: BTreeMap::new(),
            no_place_since: None,
            refusing: false,
            rebase_since: None,
            falling_asleep: false,
        }
    }

    pub fn is_level(&self) -> bool {
        matches!(self.state, State::Level)
    }

    /// Whether anything is not confirmed yet.
    pub fn waits(&self) -> bool {
        !self.held.is_empty()
    }

    /// The record that was made last and still waits. After a commit its writer waits for this one.
    pub fn last_waiting(&self) -> Option<Position> {
        self.held.back().map(|(at, _)| *at)
    }

    pub fn settled(&self) -> Option<Position> {
        self.settled
    }

    /// The last record that was made. A log that begins now follows it, also where commits are answered
    /// before they are confirmed.
    pub fn last_made(&self) -> Option<Position> {
        self.last_waiting().max(self.settled)
    }

    pub fn step(&mut self, now: Moment, event: SpaceEvent) -> Vec<SpaceAct> {
        let mut acts = Vec::new();
        if matches!(self.state, State::Ended) {
            return acts;
        }
        match event {
            SpaceEvent::Connected => {
                self.connected = true;
                self.ask(&mut acts);
            }
            SpaceEvent::Lost => {
                self.connected = false;
                // Nobody can say `no_place` now. The answer to the next `open` ends it.
                if self.is_level() {
                    self.no_place_since.get_or_insert(now);
                }
            }
            SpaceEvent::Opening(reply) => self.opening(now, reply, &mut acts),
            SpaceEvent::Reply(reply) => self.reply(reply, &mut acts),
            SpaceEvent::Saved(n) => self.saved(n, &mut acts),
            SpaceEvent::Commit {
                file,
                before,
                after,
            } => {
                self.handed.insert(file.clone(), after.clone());
                let record = Record::Commit {
                    file,
                    before,
                    after,
                };
                self.hold(record, &mut acts);
            }
            SpaceEvent::Base {
                file,
                file_len,
                after,
            } => {
                self.handed.insert(file.clone(), after.clone());
                let record = Record::Base {
                    file,
                    file_len,
                    after,
                };
                self.hold(record, &mut acts);
            }
            SpaceEvent::Gone { file } => {
                self.handed.remove(&file);
                self.hold(Record::Gone { file }, &mut acts);
            }
            SpaceEvent::Sleep { notes } => {
                self.falling_asleep = true;
                for note in notes {
                    self.hold(Record::Note { note }, &mut acts);
                }
                self.fall_asleep(&mut acts);
            }
            SpaceEvent::Unlocked { file, shown } => {
                let differs = self.handed.get(&file).is_some_and(|mark| *mark != shown);
                if holds(Rule::ShownIsHandedOver, differs) {
                    self.end(Why::NotShown, &mut acts);
                }
            }
            SpaceEvent::DiskFailed => self.end(Why::DiskFailed, &mut acts),
            SpaceEvent::Tick { busy } => self.tick(now, busy, &mut acts),
        }
        acts
    }

    fn end(&mut self, why: Why, acts: &mut Vec<SpaceAct>) {
        self.state = State::Ended;
        acts.push(SpaceAct::End(why));
    }

    fn number(&mut self) -> u64 {
        self.next_n += 1;
        self.next_n
    }

    fn next_at(&self) -> Position {
        Position {
            epoch: self.start.epoch,
            run: self.start.run,
            k: self.next_k,
        }
    }

    fn hold(&mut self, record: Record, acts: &mut Vec<SpaceAct>) {
        let at = self.next_at();
        self.next_k += 1;
        self.held.push_back((at, record.clone()));
        if self.connected {
            acts.push(SpaceAct::Send { at, record });
        }
    }

    fn ask(&mut self, acts: &mut Vec<SpaceAct>) {
        let level = match self.state {
            State::Asking => false,
            State::Level | State::SavingLevel { .. } => true,
            // Its answers may be lost with the connection, and a position is never used for something else.
            State::Bringing { .. } => return self.end(Why::StartAgain, acts),
            State::Fetching { .. } | State::Ended => return,
        };
        let files = if level {
            let at_home = |mark: &Mark| FileAtHome {
                mark: mark.clone(),
                log_follows: None,
                follows_at: None,
                trust: Trust::Whole,
            };
            let safe = self.safe.iter();
            Some(
                safe.map(|(file, mark)| (file.clone(), at_home(mark)))
                    .collect(),
            )
        } else {
            self.start.files.clone()
        };
        let first_held = self.held.front().map_or(self.next_at(), |(at, _)| *at);
        acts.push(SpaceAct::Open(Open {
            v: Version::default(),
            space: self.start.space.clone(),
            epoch: self.start.epoch,
            run: self.start.run,
            level: self.start.level,
            files,
            gone: self.start.gone.clone(),
            missing: self.start.missing.clone(),
            going_on: level.then_some(first_held),
            trial: self.start.trial,
            before_trial: self.start.before_trial.clone(),
            version: self.start.version.clone(),
        }));
    }

    fn opening(&mut self, now: Moment, reply: OpenReply, acts: &mut Vec<SpaceAct>) {
        match reply {
            OpenReply::Plan { after, files } => {
                if matches!(self.state, State::Asking) {
                    self.follow_plan(after, files, acts);
                }
            }
            OpenReply::Level => match self.state {
                State::Bringing { .. } => {
                    let start = self.held.back().map(|(at, _)| *at);
                    self.settle(start, acts);
                    // Were a trial noted as level, the old state would look like one that missed it.
                    if self.start.trial {
                        self.state = State::Level;
                        return acts.push(SpaceAct::Serve);
                    }
                    let n = self.number();
                    self.state = State::SavingLevel { n };
                    let step = DiskStep::Level {
                        run: self.start.run,
                        version: self.start.version.clone(),
                        files: self.safe.keys().cloned().collect(),
                    };
                    // All of it is safe. A disk without the note is not believed, so nothing is written before it.
                    acts.push(SpaceAct::Read);
                    acts.push(SpaceAct::Disk { n, step });
                }
                State::Level | State::SavingLevel { .. } => {
                    self.place_again(acts);
                    self.send_behind(None, acts);
                }
                _ => {}
            },
            OpenReply::NoPlace => {
                self.no_place_since.get_or_insert(now);
            }
            OpenReply::PlaceAgain => {
                self.place_again(acts);
                if matches!(self.state, State::Asking) {
                    self.ask(acts);
                }
            }
            // Who may go on early is no matter of the log.
            OpenReply::Alone { .. } => {}
            OpenReply::Rebase if self.is_level() && self.held.is_empty() => {
                self.rebase_since.get_or_insert(now);
            }
            OpenReply::Rebase => self.end(Why::Rebase, acts),
            OpenReply::OldFirst => self.end(Why::OldFirst, acts),
            OpenReply::Fenced { .. } => self.end(Why::Fenced, acts),
            OpenReply::Broken => self.end(Why::Broken, acts),
        }
    }

    fn place_again(&mut self, acts: &mut Vec<SpaceAct>) {
        self.no_place_since = None;
        if std::mem::take(&mut self.refusing) {
            acts.push(SpaceAct::Refuse(false));
        }
    }

    fn follow_plan(
        &mut self,
        after: Option<Position>,
        plans: BTreeMap<DbFile, FilePlan>,
        acts: &mut Vec<SpaceAct>,
    ) {
        let fetch = |(file, plan): (&DbFile, &FilePlan)| match plan {
            FilePlan::Fetch { mark } => Some((file.clone(), Some(mark.clone()))),
            FilePlan::Remove => Some((file.clone(), None)),
            _ => None,
        };
        let files: BTreeMap<_, _> = plans.iter().filter_map(fetch).collect();
        if let (false, Some(from)) = (files.is_empty(), after) {
            let n = self.number();
            let step = DiskStep::NoteFetching;
            self.state = State::Fetching {
                n,
                step: 0,
                from,
                files,
            };
            acts.push(SpaceAct::Disk { n, step });
            return;
        }
        let Some(home) = self.start.files.clone() else {
            return self.end(Why::StartAgain, acts);
        };
        self.state = State::Bringing { after };
        for (file, plan) in plans {
            if plan == FilePlan::SendGone {
                self.hold(Record::Gone { file }, acts);
                continue;
            }
            let Some(FileAtHome { mark, .. }) = home.get(&file) else {
                continue;
            };
            let record = match plan {
                FilePlan::SendFrom { mark: before } => Record::Commit {
                    file,
                    before,
                    after: mark.clone(),
                },
                FilePlan::SendWhole => Record::Base {
                    file,
                    file_len: 0,
                    after: mark.clone(),
                },
                _ => continue,
            };
            self.hold(record, acts);
        }
        let marks = home.into_iter().map(|(file, it)| (file, it.mark));
        self.handed = marks.collect();
        let start = Record::Start {
            after,
            files: self.handed.clone(),
            version: self.start.version.clone(),
            trial: self.start.trial,
        };
        self.hold(start, acts);
        if !holds(Rule::NothingBeforeLevel, true) {
            acts.push(SpaceAct::Serve);
        }
    }

    fn reply(&mut self, reply: LogReply, acts: &mut Vec<SpaceAct>) {
        match reply {
            LogReply::Safe { through, .. } => {
                // What a run before this one had says nothing about this one.
                if through.in_run() == (self.start.epoch, self.start.run) && self.is_level() {
                    self.settle(Some(through), acts);
                    self.fall_asleep(acts);
                }
            }
            LogReply::Gap { head } => self.gap(head, acts),
            LogReply::Fenced { .. } => self.end(Why::Fenced, acts),
            LogReply::Full => {}
            LogReply::Broken { .. } => self.end(Why::Broken, acts),
        }
    }

    fn settle(&mut self, through: Option<Position>, acts: &mut Vec<SpaceAct>) {
        while let Some((at, record)) = self.held.pop_front_if(|(at, _)| Some(*at) <= through) {
            match record {
                Record::Commit { file, after, .. } | Record::Base { file, after, .. } => {
                    self.safe.insert(file, after);
                }
                Record::Gone { file } => {
                    self.safe.remove(&file);
                }
                Record::Start { files, .. } => self.safe = files,
                Record::Note { .. } | Record::Settled => {}
            }
            self.settled = Some(at);
            if self.is_level() {
                acts.push(SpaceAct::LetGo(at));
            }
        }
    }

    fn gap(&mut self, head: Option<Position>, acts: &mut Vec<SpaceAct>) {
        let known = match self.state {
            State::Bringing { after } => {
                head == after || head.is_some_and(|at| at.in_run() == self.next_at().in_run())
            }
            State::Level | State::SavingLevel { .. } => head >= self.settled,
            _ => return,
        };
        if !known {
            return self.end(Why::StartAgain, acts);
        }
        self.send_behind(head, acts);
    }

    fn send_behind(&self, head: Option<Position>, acts: &mut Vec<SpaceAct>) {
        if self.connected {
            let behind = self.held.iter().filter(|(at, _)| Some(*at) > head);
            acts.extend(
                behind
                    .cloned()
                    .map(|(at, record)| SpaceAct::Send { at, record }),
            );
        }
    }

    fn saved(&mut self, n: u64, acts: &mut Vec<SpaceAct>) {
        match &mut self.state {
            State::SavingLevel { n: waits } if *waits == n => {
                self.state = State::Level;
                acts.push(SpaceAct::Serve);
            }
            State::Fetching {
                n: waits,
                step,
                from,
                files,
            } if *waits == n => {
                *step += 1;
                let (from, files) = (*from, files.clone());
                let next = match step {
                    1 => DiskStep::SetAside(files),
                    2 => DiskStep::Receive { from, files },
                    3 => DiskStep::SaveMarks { from, files },
                    4 => DiskStep::ClearNote,
                    _ => {
                        self.fetched(from, files);
                        return self.ask(acts);
                    }
                };
                self.next_n += 1;
                *waits = self.next_n;
                acts.push(SpaceAct::Disk {
                    n: self.next_n,
                    step: next,
                });
            }
            _ => {}
        }
    }

    fn fetched(&mut self, from: Position, files: BTreeMap<DbFile, Option<Mark>>) {
        let home = self.start.files.get_or_insert_default();
        for (file, mark) in files {
            self.start.missing.remove(&file);
            let Some(mark) = mark else {
                home.remove(&file);
                continue;
            };
            let at_home = FileAtHome {
                log_follows: Some(mark.clone()),
                mark,
                follows_at: Some(from),
                trust: Trust::Whole,
            };
            home.insert(file, at_home);
        }
        self.state = State::Asking;
    }

    fn fall_asleep(&mut self, acts: &mut Vec<SpaceAct>) {
        if self.falling_asleep && self.is_level() && self.held.is_empty() {
            self.state = State::Ended;
            acts.push(SpaceAct::Asleep);
        }
    }

    fn tick(&mut self, now: Moment, busy: bool, acts: &mut Vec<SpaceAct>) {
        let over =
            |since: Option<Moment>, limit| since.is_some_and(|since| now.since(since) >= limit);
        if over(self.no_place_since, REFUSE_AFTER) && !self.refusing {
            self.refusing = true;
            acts.push(SpaceAct::Refuse(true));
        }
        if self.rebase_since.is_some()
            && (!busy || !self.held.is_empty() || over(self.rebase_since, REBASE_AFTER))
        {
            self.end(Why::Rebase, acts);
        }
    }
}
