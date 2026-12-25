// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Machine 2: the copier beside a Space at home. It decides what is confirmed, and nobody else does.
//!
//! Nothing of it is on disk: after a restart it learns everything from the copies, the store and the Space.

mod compare;
mod confirm;
mod links;
mod plan;
mod store;
mod words;

use std::collections::{BTreeMap, BTreeSet, VecDeque};

use crate::rules::{Rule, holds};
use crate::{
    CopyObeys, DbFile, Entry, Epoch, HostId, LogReply, Mark, Millis, Moment, Numbers, Obeys, Open,
    OpenReply, Orders, Position, Run, Standing, Step, Tail, Walk,
};
pub(crate) use compare::has_all_of;
use confirm::Who;
use links::Link;
pub use plan::Place;
use store::Store;
pub use words::{HomeAct, HomeEvent, StoreHas, StoreSays};

/// A start waits so long for copies that cannot be reached.
pub const OPEN_PATIENCE: Millis = 1_000;
/// After so long without an answer a copy counts as silent, and the store is asked too.
pub const SILENT_AFTER: Millis = 500;
/// The tail goes to the store no more often.
pub const PUT_EVERY: Millis = 100;
/// How often something that did not work is tried again.
pub const AGAIN_EVERY: Millis = 1_000;
/// An answer of the store that takes longer is not waited for any more.
pub const LOST_AFTER: Millis = 10_000;
/// The same for whatever can be a lot of bytes on a thin line. Whoever is asked for that always answers,
/// and one that begins again before it is through never is.
pub const LARGE_LOST_AFTER: Millis = 1_800_000;
/// First value for [`Home::new`]: what one Space may keep in the copier's memory.
pub const TAIL_LIMIT: u64 = 64 << 20;

#[derive(Debug, Clone)]
enum Phase {
    /// No process is connected.
    Idle,
    Asked {
        open: Open,
        since: Moment,
    },
    /// The Space fetches, and will ask again.
    Fetching,
    Bringing {
        run: (Epoch, Run),
        start: Option<Position>,
    },
    Level,
    Closed,
}

pub struct Home {
    orders: Orders,
    taken: Option<Position>,
    phase: Phase,
    up: BTreeSet<HostId>,
    links: BTreeMap<HostId, Link>,
    /// What the Space sent, as far as it follows.
    walk: Walk,
    tail: Tail,
    tail_limit: u64,
    /// The tail was full and a record was not taken.
    refused: bool,
    /// The last record that came and was not taken, for whatever reason: what was answered alone may be in it.
    lacks: Option<Position>,
    confirmed: Option<Position>,
    /// The highest confirmed position that is not inside a trial.
    counted: Option<Position>,
    /// The last one of those that changed a database. The next run may leave out notes behind it.
    changed: Option<Position>,
    /// Those that wait for being confirmed.
    commits: VecDeque<Position>,
    by_store: Option<Position>,
    who: Who,
    /// Whether `confirmed` is known to include everything that ever was.
    knows: bool,
    rest: Option<(Run, BTreeMap<DbFile, Mark>)>,
    woke: bool,
    numbers: Numbers,
    store: Store,
    no_place: bool,
    /// The Space was told to begin anew.
    rebase: bool,
    told: Option<Position>,
    told_at: Moment,
    obeys: Option<Obeys>,
}

impl Home {
    /// `taken`: the head this host took over at in this epoch, from [`crate::Taken`]; the supervisor keeps it.
    /// `store_has_all`: the last [`HomeAct::NoteWho`] that was saved, or true if there was none in this epoch.
    pub fn new(
        now: Moment,
        numbers: &Numbers,
        orders: Orders,
        taken: Option<Position>,
        store_has_all: bool,
        tail_limit: u64,
    ) -> (Self, Vec<HomeAct>) {
        let mut home = Self {
            taken,
            orders: Orders {
                copies: Vec::new(),
                ..orders.clone()
            },
            phase: Phase::Idle,
            up: BTreeSet::new(),
            links: BTreeMap::new(),
            walk: Walk::default(),
            tail: Tail::default(),
            tail_limit,
            refused: false,
            lacks: None,
            confirmed: None,
            counted: None,
            changed: None,
            commits: VecDeque::new(),
            by_store: None,
            who: Who {
                store: store_has_all,
                saving: None,
            },
            knows: false,
            rest: None,
            woke: false,
            numbers: numbers.of_process(),
            store: Store::default(),
            no_place: false,
            rebase: false,
            told: None,
            told_at: now,
            obeys: None,
        };
        let acts = home.step(now, HomeEvent::Orders(orders));
        (home, acts)
    }

    pub fn epoch(&self) -> Epoch {
        self.orders.epoch
    }

    /// What is kept here because the store may lack it, with the room that each record takes.
    pub fn kept(&self) -> u64 {
        self.tail.bytes()
    }

    /// Whoever has many homes shares its memory among them. Counts from the next step on.
    pub fn keep_up_to(&mut self, limit: u64) {
        self.tail_limit = limit;
    }

    /// Whether so much more stays under the limit. Without room for 0 the next record is not taken, and sent again.
    pub fn has_room_for(&self, more: u64) -> bool {
        self.tail.bytes().saturating_add(more) <= self.tail_limit
    }

    /// A record was not taken, and the Space waits for the word that there is room again.
    pub fn is_refusing(&self) -> bool {
        self.refused
    }

    pub fn confirmed(&self) -> Option<Position> {
        self.confirmed
    }

    /// The last confirmed commit, for control. Said now and then while people write, so that a
    /// taking over that finds less is noticed.
    pub fn floor(&self) -> Option<Position> {
        self.changed
    }

    /// Whether everything that was confirmed is in the store, by the word of whoever put it there.
    pub fn is_stored(&self) -> bool {
        self.knows && self.stored() >= self.confirmed
    }

    /// How far the store has what came here, by the word of whoever put it there.
    pub fn stored(&self) -> Option<Position> {
        self.tail.stored().max(self.by_store)
    }

    /// Whether every record that ever came here, taken or not, is where whoever takes over finds it, also those nobody
    /// was told of: in the store, or where it was confirmed.
    pub fn is_handed_on(&self) -> bool {
        let last = self.walk.last();
        self.lacks <= last && last <= self.stored().max(self.confirmed)
    }

    /// Whether the store can take what lies here. Without the beginning only a new run could mend that.
    pub fn can_hand_on(&self) -> bool {
        self.tail.has_beginning()
    }

    /// It heard that somebody else is the home, or was closed: nothing is handed on any more.
    pub fn is_over(&self) -> bool {
        matches!(self.phase, Phase::Closed)
    }

    /// Whether [`Home::close`] can be believed. If not, whoever asked is told [`crate::AtRest`] too.
    pub fn knows(&self) -> bool {
        self.knows
    }

    /// Ends this epoch here and says how far everything was confirmed, never inside a trial. Puts that still
    /// end confirm nothing any more. Whoever asked gets the answer after the closing is saved and the process is gone.
    pub fn close(&mut self) -> Option<Position> {
        self.phase = Phase::Closed;
        if holds(Rule::ClosedAtAll, self.counted > self.changed) {
            self.counted
        } else {
            self.changed
        }
    }

    pub fn step(&mut self, now: Moment, event: HomeEvent) -> Vec<HomeAct> {
        let mut acts = Vec::new();
        if matches!(self.phase, Phase::Closed) {
            if let HomeEvent::Open(_) = event {
                acts.push(HomeAct::ToSpace(self.fenced_reply()));
            }
            return acts;
        }
        match event {
            HomeEvent::Orders(orders) => self.obey(now, orders, &mut acts),
            HomeEvent::Up(host) => {
                self.up.insert(host.clone());
                self.ask_head(now, &host, &mut acts);
            }
            HomeEvent::Down(host) => {
                self.up.remove(&host);
                if let Some(link) = self.links.get_mut(&host) {
                    link.is_new_line();
                }
            }
            HomeEvent::Head { n, host, head } => self.head(now, &host, n, head, &mut acts),
            HomeEvent::Reply { host, since, reply } => {
                self.reply(now, &host, since, reply, &mut acts);
            }
            HomeEvent::Open(open) => self.open(now, open, &mut acts),
            HomeEvent::Record(entry) => self.record(now, &entry, &mut acts),
            HomeEvent::SpaceGone => {
                self.phase = Phase::Idle;
                self.rest = None;
                self.woke = false;
                self.rebase = false;
                self.walk.give_up_opening();
            }
            HomeEvent::AtRest { level, files } => {
                if matches!(self.phase, Phase::Idle) {
                    self.rest = Some((level, files));
                }
            }
            HomeEvent::Noted(n) => {
                if let Some((_, store)) = self.who.saving.take_if(|it| it.0 == n) {
                    self.who.store = store;
                }
            }
            HomeEvent::Store { n, says } => self.store_says(n, says),
            HomeEvent::Put { n, done } => self.put_ended(n, done),
            HomeEvent::Mark { n, there } => self.mark_read(n, there, &mut acts),
            HomeEvent::Tick => {}
        }
        self.look(now, &mut acts);
        acts
    }

    /// What follows from the state, whatever happened last.
    fn look(&mut self, now: Moment, acts: &mut Vec<HomeAct>) {
        if matches!(self.phase, Phase::Closed) {
            return;
        }
        self.plan(now, acts);
        self.confirm(acts);
        self.tend_links(now, acts);
        self.tend_store(now, acts);
        self.compare_with_rest(now, acts);
        self.confirm(acts);
        self.free(acts);
        self.report(acts);
    }

    fn number(&mut self) -> u64 {
        self.numbers.take()
    }

    fn fenced_reply(&self) -> OpenReply {
        OpenReply::Fenced {
            epoch: self.orders.epoch,
            home: None,
        }
    }

    fn fence(&mut self, acts: &mut Vec<HomeAct>) {
        self.phase = Phase::Closed;
        acts.push(HomeAct::ToSpace(self.fenced_reply()));
        acts.push(HomeAct::EndSpace);
    }

    fn obey(&mut self, now: Moment, orders: Orders, acts: &mut Vec<HomeAct>) {
        if orders.epoch != self.orders.epoch || orders.change < self.orders.change {
            return;
        }
        if holds(
            Rule::StoreNumber,
            orders.stores.now != self.orders.stores.now,
        ) {
            self.tail.store_is_new();
            self.by_store = None;
            self.store = Store::default();
        }
        let mut old = std::mem::take(&mut self.links);
        let mut new = Vec::new();
        for place in &orders.copies {
            let same = old
                .remove(&place.host)
                .filter(|link| link.since == place.since);
            let mut link = same.unwrap_or_else(|| {
                new.push(place.host.clone());
                Link::new(place.since)
            });
            link.counts = place.counts;
            self.links.insert(place.host.clone(), link);
        }
        self.orders = orders;
        for host in new {
            self.ask_head(now, &host, acts);
        }
    }

    fn record(&mut self, now: Moment, entry: &Entry, acts: &mut Vec<HomeAct>) {
        let (Phase::Bringing { .. } | Phase::Level) = self.phase else {
            return;
        };
        if self.tail.bytes() > self.tail_limit {
            self.refused = true;
            self.lacks = self.lacks.max(Some(entry.at));
            return;
        }
        match self.walk.take(entry) {
            Ok(Step::Known) => {
                acts.extend(self.safe_reply());
                return;
            }
            Ok(Step::Waits) => {}
            Ok(Step::On) => {
                self.went_on(entry);
                self.tail.push(entry.clone());
            }
            Ok(Step::Began { after, before }) => {
                self.began(after, entry.at);
                self.tail.began(after, before, entry.clone());
                if let Phase::Bringing { start, .. } = &mut self.phase {
                    *start = Some(entry.at);
                }
            }
            Err(_) => {
                self.lacks = self.lacks.max(Some(entry.at));
                let head = self.walk.last();
                acts.push(HomeAct::Reply(LogReply::Gap { head }));
                return;
            }
        }
        self.pass_on(now, entry, acts);
    }

    fn safe_reply(&self) -> Option<HomeAct> {
        let (Phase::Level, Some(through)) = (&self.phase, self.confirmed) else {
            return None;
        };
        Some(HomeAct::Reply(LogReply::Safe {
            through,
            stored: None,
            store: self.orders.stores.now,
        }))
    }

    /// A record was taken that is not confirmed yet.
    fn waits(&self) -> bool {
        self.walk.last() > self.confirmed && !matches!(self.phase, Phase::Idle)
    }

    /// Memory: what the store and every copy that can be reached have, and more if there is too much.
    fn free(&mut self, acts: &mut Vec<HomeAct>) {
        let reached = self.links.iter().filter(|(host, _)| self.up.contains(host));
        let behind = reached.map(|(_, link)| link.through).min();
        let mut to = self.tail.stored().min(behind.unwrap_or(self.tail.stored()));
        if self.tail.bytes() > self.tail_limit {
            to = self.tail.stored().max(self.by_copies());
        }
        let before = self.tail.begin();
        if let Some(to) = to {
            self.tail.drop_to(to);
            if self.tail.begin() != before {
                acts.push(HomeAct::Drop(to));
            }
        }
        if self.refused && self.tail.bytes() <= self.tail_limit {
            self.refused = false;
            let head = self.walk.last();
            acts.push(HomeAct::Reply(LogReply::Gap { head }));
        }
    }

    /// Said again only when something else than the head changed.
    fn report(&mut self, acts: &mut Vec<HomeAct>) {
        let has_all = |at: Option<Position>| {
            let lacks = !self.knows || at < self.confirmed;
            !holds(Rule::HasAll, lacks)
        };
        let copies = self.links.iter().map(|(host, link)| CopyObeys {
            host: host.clone(),
            since: link.since,
            counts: link.counts,
            has_all: link.through.is_some() && has_all(link.through),
        });
        let obeys = Obeys {
            epoch: self.orders.epoch,
            change: self.orders.change,
            head: self.changed,
            copies: copies.collect(),
            store_has_all: has_all(self.by_store),
            is_stored: self.is_stored(),
        };
        let news = self.obeys.as_ref().is_none_or(|last| {
            (last.change, &last.copies, last.store_has_all)
                != (obeys.change, &obeys.copies, obeys.store_has_all)
        });
        if news {
            self.obeys = Some(obeys.clone());
            acts.push(HomeAct::Obeys(obeys));
        }
    }

    /// A sleeping Space that lies nowhere but at home, and nothing is kept here that could be put
    /// somewhere: the copies that had it are gone, and the store is not known to have it.
    fn is_alone(&self) -> bool {
        let some_count = self.links.values().any(|link| link.counts);
        let nothing_kept = self.tail.is_empty() && self.tail.stored().is_none();
        !some_count && nothing_kept && self.by_store < self.confirmed
    }

    /// After a restart only the note knows who has everything. If the marks there are those of the
    /// disk, that is what was confirmed.
    fn compare_with_rest(&mut self, now: Moment, acts: &mut Vec<HomeAct>) {
        let (Phase::Idle, false, Some((level, files))) =
            (&self.phase, self.woke, self.rest.clone())
        else {
            return;
        };
        if self.knows && !holds(Rule::WakeAlone, self.is_alone()) {
            return;
        }
        let equal = |standing: &Standing| standing.at.run >= level && standing.files == files;
        let mut counting = self.links.values().filter(|link| link.counts);
        let copies = self.links.values().filter_map(Link::standing);
        let copy = copies.filter(|it| equal(it)).map(|it| it.at).max();
        let all_said = counting.all(|link| link.said.is_some());
        let store_is_named = holds(Rule::WhoHasAll, self.who.store);
        if copy.is_some() && all_said && !store_is_named {
            self.knows = true;
            self.rise(copy);
            return;
        }
        let some_count = self.links.values().any(|link| link.counts);
        if some_count && !all_said {
            return;
        }
        // An older folder and a store that is just as far behind are equal too, and prove nothing.
        if some_count && holds(Rule::WhoHasAll, !self.who.store) {
            self.woke = true;
            acts.push(HomeAct::Wake);
            return;
        }
        let Some(has) = self.store_now(now, Moment::default(), acts) else {
            return;
        };
        match has.now.map(|chain| chain.standing).filter(equal) {
            Some(standing) => {
                self.knows = true;
                self.rise(Some(standing.at));
                // Only with an own look at the mark does this confirm anything.
                self.tail = Tail::after(Some(standing.at));
                self.tail.is_stored(standing.at);
                self.walk = Walk::from(Some(standing));
            }
            None => {
                self.woke = true;
                acts.push(HomeAct::Wake);
            }
        }
    }
}
