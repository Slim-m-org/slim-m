// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The home's side of the store: what it has, putting the tail there, and the own `closed` mark.

use super::{
    AGAIN_EVERY, Home, HomeAct, LARGE_LOST_AFTER, LOST_AFTER, PUT_EVERY, Phase, StoreHas, StoreSays,
};
use crate::rules::{Rule, holds};
use crate::{Begin, Chain, Entry, Millis, Moment, OpenReply, Position};

#[derive(Debug, Clone, Copy)]
struct Asked<T> {
    n: u64,
    at: Moment,
    what: T,
}

#[derive(Debug, Clone, Default)]
pub struct Store {
    reading: Option<Asked<()>>,
    /// The last answer, and when it was asked for.
    read: Option<(Moment, StoreHas)>,
    tried: Option<Moment>,
    /// The last thing that was asked did not work.
    away: bool,
    put: Option<Asked<Position>>,
    put_at: Option<Moment>,
    mark: Option<Asked<Position>>,
    mark_at: Option<Moment>,
    /// Since when nobody is known who has the beginning.
    lacks: Option<Moment>,
}

fn over(since: Option<Moment>, limit: Millis, now: Moment) -> bool {
    since.is_none_or(|since| now.since(since) >= limit)
}

impl Home {
    pub(super) fn store_says(&mut self, n: u64, says: StoreSays) {
        let Some(asked) = self.store.reading.take_if(|it| it.n == n) else {
            return;
        };
        self.store.away = matches!(says, StoreSays::Away);
        if let StoreSays::Has(has) = says {
            self.store.read = Some((asked.at, has));
        }
    }

    /// What the store had at `not_before` or later; asks if that is not known yet.
    pub(super) fn store_now(
        &mut self,
        now: Moment,
        not_before: Moment,
        acts: &mut Vec<HomeAct>,
    ) -> Option<StoreHas> {
        if let Some((at, has)) = &self.store.read
            && *at >= not_before
        {
            return Some(has.clone());
        }
        let store = &mut self.store;
        store
            .reading
            .take_if(|it| over(Some(it.at), LARGE_LOST_AFTER, now));
        if store.reading.is_none() && over(store.tried, AGAIN_EVERY, now) {
            let n = self.number();
            self.store.tried = Some(now);
            self.store.reading = Some(Asked {
                n,
                at: now,
                what: (),
            });
            acts.push(HomeAct::ReadStore {
                n,
                stores: self.orders.stores.clone(),
            });
        }
        None
    }

    /// What it said lacks something, so it is asked again.
    pub(super) fn forget_store_word(&mut self) {
        self.store.read = None;
    }

    pub(super) fn store_is_away(&self) -> bool {
        self.store.away
    }

    /// The store that confirms, alone.
    pub(super) fn store_holds(&self, at: Position) -> bool {
        let has = self.store.read.as_ref().map(|(_, has)| has);
        let chain = has.and_then(|has| has.now.as_ref());
        chain.is_some_and(|chain| chain.holds(at))
    }

    /// All stores of the lease together.
    pub(super) fn stores_hold(&self, at: Position) -> bool {
        let has = self.store.read.as_ref().map(|(_, has)| has);
        let chain = has.and_then(|has| has.all.as_ref());
        chain.is_some_and(|chain| chain.holds(at))
    }

    pub(super) fn asked_store(&self) -> bool {
        self.store.read.is_some()
    }

    pub(super) fn put_ended(&mut self, n: u64, done: bool) {
        let Some(put) = self.store.put.take_if(|it| it.n == n) else {
            return;
        };
        self.store.away = !done;
        if done && self.tail.is_stored(put.what) && !holds(Rule::ReadMark, true) {
            self.by_store = self.by_store.max(Some(put.what));
        }
    }

    pub(super) fn mark_read(&mut self, n: u64, there: Option<bool>, acts: &mut Vec<HomeAct>) {
        let Some(mark) = self.store.mark.take_if(|it| it.n == n) else {
            return;
        };
        self.store.away = there.is_none();
        match there {
            Some(true) => self.fence(acts),
            Some(false) => self.by_store = self.by_store.max(Some(mark.what)),
            None => {}
        }
    }

    pub(super) fn tend_store(&mut self, now: Moment, acts: &mut Vec<HomeAct>) {
        if matches!(self.phase, Phase::Closed) {
            return;
        }
        if matches!(self.phase, Phase::Level) && self.tail.has_beginning() {
            // Only a start needs it, and it is as long as the log of the Space.
            self.store.read = None;
        }
        if self.copies_do_it(now) {
            self.store.lacks = None;
            return self.has_place(true, acts);
        }
        let store = &mut self.store;
        store.put.take_if(|it| over(Some(it.at), LOST_AFTER, now));
        store.mark.take_if(|it| over(Some(it.at), LOST_AFTER, now));
        self.put_tail(now, acts);
        self.look_at_mark(now, acts);
        // A long reading goes on, but whoever writes hears after a while that nothing gets there.
        let reads_long = |it: &Asked<()>| over(Some(it.at), LOST_AFTER, now);
        let away = self.store.away || self.store.reading.as_ref().is_some_and(reads_long);
        if self.waits() || self.no_place {
            self.has_place(!away, acts);
        }
    }

    fn put_tail(&mut self, now: Moment, acts: &mut Vec<HomeAct>) {
        let Some(last) = self.tail.last().or(match self.tail.begin() {
            Begin::After(at) => Some(at),
            _ => None,
        }) else {
            return;
        };
        if !self.tail.has_beginning() && !self.find_beginning(now, acts) {
            return;
        }
        let new = self.tail.stored() < Some(last);
        if !new || self.store.put.is_some() || !over(self.store.put_at, PUT_EVERY, now) {
            return;
        }
        let mut entries: Vec<Entry> = self.tail.behind(self.tail.stored()).cloned().collect();
        // Whoever reads this and does not find so much knows that something is missing.
        if let Some(last) = entries.last_mut() {
            last.settled = last.settled.max(self.counted);
        }
        let n = self.number();
        self.store.put_at = Some(now);
        self.store.put = Some(Asked {
            n,
            at: now,
            what: last,
        });
        acts.push(HomeAct::Put {
            n,
            store: self.orders.stores.now,
            entries,
        });
    }

    /// What is kept here is worth nothing in the store without what comes before it.
    fn find_beginning(&mut self, now: Moment, acts: &mut Vec<HomeAct>) -> bool {
        if !holds(Rule::Beginning, true) {
            return true;
        }
        let since = *self.store.lacks.get_or_insert(now);
        let known = self
            .store
            .read
            .as_ref()
            .and_then(|(_, has)| has.now.clone());
        if known.is_some_and(|chain| self.join(&chain)) {
            return true;
        }
        let Some(has) = self.store_now(now, since, acts) else {
            return false;
        };
        if has.now.is_some_and(|chain| self.join(&chain)) {
            return true;
        }
        // Asked again later, for a copy may still bring it.
        self.store.lacks = Some(now);
        if self.a_copy_will_store(now) || self.rebase {
            return false;
        }
        let run = matches!(self.phase, Phase::Level | Phase::Bringing { .. });
        if holds(Rule::Rebase, run) {
            self.rebase = true;
            acts.push(HomeAct::ToSpace(OpenReply::Rebase));
        } else if holds(Rule::RebaseAsleep, matches!(self.phase, Phase::Idle)) && !self.woke {
            self.woke = true;
            acts.push(HomeAct::Wake);
        }
        false
    }

    /// Notes the last record that is kept here and that the store has too.
    fn join(&mut self, chain: &Chain) -> bool {
        let begin = match self.tail.begin() {
            Begin::After(at) => Some(at),
            _ => None,
        };
        let kept = self.tail.entries().map(|entry| entry.at);
        let both = begin.into_iter().chain(kept).rfind(|at| chain.holds(*at));
        both.is_some_and(|at| self.tail.is_stored(at) || self.tail.stored().is_some())
    }

    fn look_at_mark(&mut self, now: Moment, acts: &mut Vec<HomeAct>) {
        let stored = self.tail.stored();
        if stored <= self.by_store || self.store.mark.is_some() {
            return;
        }
        let Some(what) = stored else { return };
        if self.store.away && !over(self.store.mark_at, PUT_EVERY, now) {
            return;
        }
        let n = self.number();
        self.store.mark_at = Some(now);
        self.store.mark = Some(Asked { n, at: now, what });
        acts.push(HomeAct::ReadMark {
            n,
            store: self.orders.stores.now,
        });
    }

    pub(super) fn has_place(&mut self, has: bool, acts: &mut Vec<HomeAct>) {
        // While a plan is being made the plan itself is the good news.
        let asked = matches!(self.phase, Phase::Asked { .. });
        if has == self.no_place && !(has && asked) && !matches!(self.phase, Phase::Idle) {
            self.no_place = !has;
            acts.push(HomeAct::ToSpace(if has {
                OpenReply::PlaceAgain
            } else {
                OpenReply::NoPlace
            }));
        }
    }
}
