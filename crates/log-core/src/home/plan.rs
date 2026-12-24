// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A Space asks what the second place lacks, or what it lacks itself.

use super::compare::{Here, any_has, compare, lacks_one, takes_away, usable};
use super::{Home, HomeAct, OPEN_PATIENCE, Phase};
use crate::chain::is_late;
use crate::rules::{Rule, holds};
use crate::{
    DbFile, FilePlan, HostId, Mark, Moment, Open, OpenReply, Position, Standing, Tail, Trust, Walk,
};

/// Where a whole state can be fetched.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Place {
    Copy(HostId),
    Store,
}

impl Home {
    pub(super) fn open(&mut self, now: Moment, open: Open, acts: &mut Vec<HomeAct>) {
        if open.epoch != self.orders.epoch {
            acts.push(HomeAct::ToSpace(self.fenced_reply()));
            return;
        }
        self.rest = None;
        self.rebase = false;
        self.no_place = false;
        self.walk.give_up_opening();
        if let Some(first) = open.going_on {
            return self.go_on(&open, first, acts);
        }
        let hosts: Vec<_> = self.links.keys().cloned().collect();
        self.phase = Phase::Asked { open, since: now };
        for host in hosts {
            self.ask_head(now, &host, acts);
        }
    }

    /// The Space is level and knows better than anybody what was confirmed.
    fn go_on(&mut self, open: &Open, first: Position, acts: &mut Vec<HomeAct>) {
        let before = first.k.checked_sub(1).map(|k| Position { k, ..first });
        let known = self.walk.at().is_some_and(|at| Some(at) >= before);
        if !known {
            // A trial's way back is not known here, so its process begins anew.
            let (Some(at), Some(files), false) = (before, &open.files, open.trial) else {
                acts.push(HomeAct::ToSpace(OpenReply::Rebase));
                return;
            };
            let files = files
                .iter()
                .map(|(file, it)| (file.clone(), it.mark.clone()));
            self.walk = Walk::from(Some(Standing {
                at,
                files: files.collect(),
                version: Some(open.version.clone()),
                notes: Default::default(),
                gone: open.gone.clone(),
                before_trial: None,
            }));
            self.tail = Tail::after(Some(at));
        }
        self.rise(before);
        self.knows = true;
        self.phase = Phase::Level;
        acts.push(HomeAct::ToSpace(OpenReply::Level));
        acts.extend(self.safe_reply());
    }

    pub(super) fn plan(&mut self, now: Moment, acts: &mut Vec<HomeAct>) {
        let Phase::Asked { open, since } = &self.phase else {
            return;
        };
        let (open, since) = (open.clone(), *since);
        // Whoever brought the last run here knows all of it, so nobody has to be asked.
        let own = self.walk.standing.clone();
        if let Some(own) = own.filter(|_| self.knows)
            && self.go_on_after(now, &open, Some(&own), false, acts)
        {
            return;
        }
        let counting = || self.links.values().filter(|link| link.counts);
        let all_said = counting().all(|link| link.said.is_some());
        let some_count = counting().next().is_some();
        if !all_said && now.since(since) < OPEN_PATIENCE {
            return;
        }
        let said = self.links.values().filter_map(|link| link.standing());
        let said = said.filter(|it| !self.is_late(it));
        let copies = said
            .map(|it| usable(it, &open))
            .max_by_key(|it| it.at)
            .cloned();
        let doubtful = open.files.is_none()
            || any_has(&open, Trust::Touched)
            || any_has(&open, Trust::Unproven);
        let low = copies.as_ref().is_none_or(|it| it.at.run < open.level);
        // The files here may be older than they look, so whoever has everything must be heard.
        let nobody_said = some_count && counting().all(|link| link.said.is_none());
        if !self.who.store && holds(Rule::WhoHasAll, nobody_said) {
            return self.has_place(false, acts);
        }
        let only_store = holds(Rule::WhoHasAll, self.who.store);
        let store = if !some_count || !all_said || low || doubtful || only_store {
            let Some(store) = self.store_now(now, since, acts) else {
                let away = self.store_is_away();
                return self.has_place(!away, acts);
            };
            Some(store)
        } else {
            None
        };
        let there = store.iter().flat_map(|has| &has.all);
        let there = there.map(|chain| usable(&chain.standing, &open));
        let there = there.cloned().chain(copies).max_by_key(|it| it.at);
        let all = all_said && store.is_some();
        if self.go_on_after(now, &open, there.as_ref(), all, acts) {
            return;
        }
        if all {
            self.nobody_has_it(there.as_ref(), acts);
        } else if store.is_none() {
            // Something has to be fetched, and that needs the store's word too.
            self.ask_store_too(now, since, &open, acts);
        } else {
            self.has_place(false, acts);
        }
    }

    /// A copy that filled itself from the store may have found there what a closed home wrote too late.
    fn is_late(&self, standing: &Standing) -> bool {
        let at = standing.counting().at;
        holds(Rule::LateRuns, is_late(at, self.orders.epoch, self.taken))
    }

    fn ask_store_too(&mut self, now: Moment, since: Moment, open: &Open, acts: &mut Vec<HomeAct>) {
        let Some(store) = self.store_now(now, since, acts) else {
            let away = self.store_is_away();
            return self.has_place(!away, acts);
        };
        let said = self.links.values().filter_map(|link| link.standing());
        let said = said.filter(|it| !self.is_late(it));
        let there = said.chain(store.all.iter().map(|chain| &chain.standing));
        let there = there
            .map(|it| usable(it, open))
            .max_by_key(|it| it.at)
            .cloned();
        if !self.go_on_after(now, open, there.as_ref(), true, acts) {
            self.nobody_has_it(there.as_ref(), acts);
        }
    }

    /// Something that was confirmed, or that the taking over found, came after this state.
    fn is_behind(&self, there: Option<&Standing>) -> bool {
        there.is_some_and(|it| Some(it.at) < self.last_known())
    }

    fn last_known(&self) -> Option<Position> {
        self.counted.max(self.taken)
    }

    /// An older state may only mean that a place has not said yet what it got since: then it is waited for.
    fn nobody_has_it(&mut self, there: Option<&Standing>, acts: &mut Vec<HomeAct>) {
        if holds(Rule::NotBehind, self.is_behind(there)) {
            self.forget_store_word();
            self.has_place(false, acts);
        } else {
            acts.push(HomeAct::ToSpace(OpenReply::Broken));
        }
    }

    /// Makes the plan if it can be made from this state. `all`: every copy that counts and the store were asked.
    fn go_on_after(
        &mut self,
        now: Moment,
        open: &Open,
        there: Option<&Standing>,
        all: bool,
        acts: &mut Vec<HomeAct>,
    ) -> bool {
        let there = there.map(|it| usable(it, open));
        let there = there.filter(|it| !holds(Rule::LevelRun, it.at.run < open.level));
        let behind = self.is_behind(there);
        let mut plans = Default::default();
        let here = Here {
            level: open.level,
            files: open.files.as_ref(),
            gone: &open.gone,
        };
        if let Some(there) = there {
            let Ok(found) = compare(&here, there) else {
                return false;
            };
            plans = found;
        }
        let fetches = |plan: &FilePlan| matches!(plan, FilePlan::Fetch { .. } | FilePlan::Remove);
        let fetch = open.files.is_none() || plans.values().any(fetches);
        if fetch {
            let Some(there) = there else { return false };
            let last = self.last_known().filter(|_| behind);
            let loses = last.is_some_and(|last| takes_away(open, &plans, last));
            if holds(Rule::NotBehind, loses) {
                return false;
            }
            if holds(Rule::FetchFromWhole, !all) {
                return false;
            }
            self.phase = Phase::Fetching;
            self.no_place = false;
            acts.push(plan_reply(Some(there.at), plans));
            // The program that knows only this state goes on from it, whatever was sent here before.
            self.walk = Walk::from(Some(there.clone()));
            return true;
        }
        // Somebody who was not asked yet may still have it. If nobody has, nothing in it was confirmed.
        if !all && holds(Rule::NewIsNamed, lacks_one(open, there)) {
            return false;
        }
        if open.trial {
            let counts = there.map(|it| &it.counting().files);
            let same = counts.is_some() && counts == open.before_trial.as_ref();
            if holds(Rule::TrialAfterAll, !same) {
                acts.push(HomeAct::ToSpace(OpenReply::OldFirst));
                self.phase = Phase::Fetching;
                return true;
            }
        }
        let sent_touched = plans.iter().any(|(file, plan)| {
            let home = open.files.as_ref().and_then(|files| files.get(file));
            let touched = home.is_some_and(|home| home.trust == Trust::Touched);
            touched && *plan == FilePlan::SendWhole
        });
        if holds(Rule::FetchFromWhole, sent_touched && !all) {
            return false;
        }
        let kept = !plans.is_empty() && plans.values().all(|plan| *plan == FilePlan::Keep);
        if let (true, Some(there), Some(known)) = (behind && kept, there, self.last_known()) {
            acts.push(HomeAct::BothOlder {
                at: there.at,
                known,
            });
        }
        // Everything is here and goes out whole: whatever a place has already, that can follow it.
        let begins = !holds(Rule::NotBehind, behind)
            && there.is_some_and(|there| self.has_way_to(now, there));
        let after = there.filter(|_| begins).map(|it| it.at);
        if after.is_none() {
            if open.trial {
                acts.push(HomeAct::ToSpace(OpenReply::OldFirst));
                self.phase = Phase::Fetching;
                return true;
            }
            let files = open.files.iter().flatten();
            // Of touched files it must be sure that nobody has anything later.
            if open.files.is_none()
                || (open.level > 0 && holds(Rule::GoneIsNoted, !open.missing.is_empty()))
                || any_has(open, Trust::Unproven)
                || (any_has(open, Trust::Touched) && !all)
            {
                return false;
            }
            plans = files
                .map(|(file, _)| (file.clone(), FilePlan::SendWhole))
                .collect();
            // This run begins anew; looking for the beginning of what was kept would only end it again.
            self.tail = Tail::default();
        }
        self.walk = Walk::from(there.filter(|_| begins).cloned());
        if let Some(at) = after
            && !self.tail.follows(at)
        {
            self.tail = Tail::after(Some(at));
        }
        self.phase = Phase::Bringing {
            run: (open.epoch, open.run),
            start: None,
        };
        self.no_place = false;
        acts.push(plan_reply(after, plans));
        true
    }

    /// Whether what follows this state would be worth something: a copy has it, or the store can get it.
    fn has_way_to(&self, now: Moment, there: &Standing) -> bool {
        let stored = self.store_holds(there.at);
        let kept = self.tail.has_beginning() && self.tail.follows(there.at);
        stored || kept || self.copies_do_it(now) || !self.asked_store()
    }

    /// Where a [`FileSay::Database`](crate::FileSay::Database) can be answered from. Empty means `missing`: only what the
    /// plan of this start names is given, and only while that start fetches.
    pub fn fetches(&self, file: &DbFile, mark: &Mark, from: Position) -> Vec<Place> {
        let planned = self.walk.standing.as_ref();
        let planned = planned.filter(|it| it.at == from && it.files.get(file) == Some(mark));
        if matches!(self.phase, Phase::Fetching) && planned.is_some() {
            self.whole_at(from)
        } else {
            Vec::new()
        }
    }

    /// Hosts that said they are exactly there, and the store.
    pub fn whole_at(&self, at: Position) -> Vec<Place> {
        let is = |it: &Standing| it.at == at || it.counting().at == at;
        let copies = self
            .links
            .iter()
            .filter(|(_, link)| link.standing().is_some_and(is));
        let mut places: Vec<_> = copies.map(|(host, _)| Place::Copy(host.clone())).collect();
        if self.stores_hold(at) {
            places.push(Place::Store);
        }
        places
    }
}

fn plan_reply(
    after: Option<Position>,
    files: std::collections::BTreeMap<crate::DbFile, FilePlan>,
) -> HomeAct {
    HomeAct::ToSpace(OpenReply::Plan { after, files })
}
