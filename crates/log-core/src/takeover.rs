// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Machine 4: this host becomes the home of a Space.
//!
//! Nothing of it but "closed here" has to survive a restart: it simply begins again.

use std::collections::{BTreeMap, BTreeSet};

use crate::home::has_all_of;
use crate::home::{AGAIN_EVERY, LARGE_LOST_AFTER};
use crate::rules::{Rule, holds};
use crate::{
    AtRest, Chain, Epoch, HostId, Millis, Moment, Numbers, OldHome, Position, Run, ServerVersion,
    TakeOrders,
};

/// Records that were confirmed and that nobody has are looked for so long.
pub const BROKEN_AFTER: Millis = 10_000;

#[derive(Debug, Clone)]
pub enum TakeEvent {
    Saved(u64),
    /// This old home saved that every epoch below this one is over, and its Space has ended.
    Closed {
        host: HostId,
        /// Its own. A host that came back anew does not speak for the one before it.
        generation: u64,
        below: Epoch,
        head: Option<Position>,
        /// Only from a home that began anew and does not know [`Home::knows`](crate::Home::knows).
        files: Option<AtRest>,
        /// Up to there a takeover brought everything to it.
        placed: Option<Position>,
    },
    /// The `closed` mark of a host that was declared lost was looked for in this store.
    Mark {
        store: u64,
        host: HostId,
        generation: u64,
        there: bool,
    },
    /// Everything was read and put together with [`crate::Heap::chain`].
    Gathered {
        n: u64,
        chain: Option<Box<Chain>>,
        /// From [`crate::Heap::highest_run`].
        highest_run: Run,
    },
    /// The store could not be read, or its `ready` is not there.
    Away {
        n: u64,
    },
    /// A newer lease of the same epoch: an old home that was asked may be lost by now, or the
    /// stores are others.
    Lease(TakeOrders),
    Tick,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TakeAct {
    /// Every epoch below the new one is over on this host. End the Space's process here if there is
    /// one, or it goes on with the files that may be kept. Drop its [`crate::Copy`] too and keep
    /// the files: a write still under way must not be answered, for it may miss the reading that follows.
    /// A step into its databases that had begun is finished first, see [`crate::CopyDisk::unfinished`].
    /// Then force the note to disk and say `Saved(n)`.
    SaveClosed {
        n: u64,
        below: Epoch,
    },
    AskClose {
        host: HostId,
        below: Epoch,
    },
    /// Look for the mark in this store, and then for `ready`.
    LookForMark {
        store: u64,
        host: HostId,
        generation: u64,
    },
    /// Read the segments of all writers and the snapshots, and add this host's own journal and
    /// databases as a copy. The listing must begin after this was asked.
    ///
    /// All of these stores have to be read; if one cannot be, the answer is `Away`.
    Gather {
        n: u64,
        stores: Vec<u64>,
    },
    /// Put this state in the place of the home's files here, with the same steps as a fetch (note
    /// "fetching" first, clear it last), note its run as level in both places, then say `Saved(n)`.
    Place {
        n: u64,
        chain: Box<Chain>,
    },
    Taken(Taken),
    /// What was confirmed is nowhere to be found. A person is called;
    /// nothing is touched, and the looking goes on.
    Broken,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Taken {
    pub head: Option<Position>,
    pub highest_run: Run,
    /// Of the last `start` that is not a trial. Missing with `kept_own`, for the others may not know
    /// it: then the version in the level note beside the files counts.
    pub version: Option<ServerVersion>,
    /// Something that was confirmed is missing, and [`TakeOrders::takes_less`] allowed it.
    pub has_less: bool,
    /// This host ran the Space last, and its own files may hold more than anybody else has. If a
    /// `trial` note lies there, the second files are put back at the next start as always.
    pub kept_own: bool,
}

enum Phase {
    Saving(u64),
    Closing,
    Gathering(u64),
    /// The store could not be read, or something is missing in it.
    Waiting,
    Placing {
        n: u64,
        taken: Taken,
    },
    Done,
}

/// The Space's files on this host.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct OwnFiles {
    /// The last level run, and its epoch: a cut-off old home may count higher and is not later.
    pub epoch: Epoch,
    pub level: Run,
    /// A takeover put them there and no run was level here since: then they reach only this far.
    pub placed: Option<Position>,
    /// The last epoch in which this host took the Space over, and nothing while the files are those
    /// of a trial. A run of it that was never level brought only what lies here.
    pub ran: Option<Epoch>,
    /// The home here said at its end what was confirmed, and nothing began anew since. Otherwise
    /// the files may be older ones of the same run, and only somebody else can tell.
    pub knows: bool,
}

impl OwnFiles {
    /// Whether these files can be from before `told`, although it is of their last run.
    fn may_lack(&self, told: Option<Position>) -> bool {
        let is_same = |at: Position| at.in_run() == (self.epoch, self.level);
        !self.knows && self.placed.is_none() && told.is_some_and(is_same)
    }

    fn reach(&self, at: Option<Position>) -> bool {
        let before = |ran: Epoch| self.placed.is_none_or(|placed| placed.epoch < ran);
        let is_own = |ran: Epoch| at.is_some_and(|at| at.epoch == ran) && before(ran);
        if holds(Rule::OwnEpoch, self.ran.is_some_and(is_own)) {
            return true;
        }
        match self.placed {
            Some(placed) => Some(placed) >= at,
            None => at.is_none_or(|at| at.in_run() <= (self.epoch, self.level)),
        }
    }
}

pub struct TakeOver {
    orders: TakeOrders,
    own: Option<OwnFiles>,
    phase: Phase,
    /// Old homes that said themselves that they are closed.
    closed: BTreeSet<(HostId, u64)>,
    /// Host, generation and store of every mark that was seen.
    marks: BTreeSet<(HostId, u64, u64)>,
    /// The highest position that control or an old home named.
    must: Option<Position>,
    /// The old homes and copies that named one, for whoever has to find it.
    named: BTreeMap<HostId, Position>,
    /// The highest position that a takeover brought to an old home.
    told: Option<Position>,
    /// What old homes have that do not know how much of it was confirmed.
    at_rest: BTreeMap<(HostId, u64), AtRest>,
    tried: Moment,
    short_since: Option<Moment>,
    numbers: Numbers,
}

impl TakeOver {
    /// `own`: missing if there are no files here, if they are older than the note outside the folder,
    /// or if one that is named there is not. A fetch that was cut off is undone at the next start, so
    /// what lay there before it counts.
    pub fn new(
        now: Moment,
        numbers: &Numbers,
        orders: TakeOrders,
        own: Option<OwnFiles>,
    ) -> (Self, Vec<TakeAct>) {
        let below = orders.epoch;
        let numbers = numbers.of_process();
        let n = numbers.take();
        let mut take = Self {
            must: orders.head,
            named: BTreeMap::new(),
            told: None,
            orders,
            own,
            phase: Phase::Saving(n),
            closed: BTreeSet::new(),
            marks: BTreeSet::new(),
            at_rest: BTreeMap::new(),
            tried: now,
            short_since: None,
            numbers,
        };
        if !holds(Rule::Floor, take.must.is_some()) {
            take.must = None;
        }
        let mut acts = vec![TakeAct::SaveClosed { n, below }];
        if !holds(Rule::CloseFirst, true) {
            take.gather(now, &mut acts);
        }
        (take, acts)
    }

    pub fn is_done(&self) -> bool {
        matches!(self.phase, Phase::Done)
    }

    /// How far it has to reach, and the hosts where more may lie: who reaches that far, or has files that may hold
    /// more than it can say.
    pub fn waits_for(&self) -> (Option<Position>, BTreeSet<&HostId>) {
        let reach = self.named.iter().filter(|(_, at)| Some(**at) >= self.must);
        let rest = self.at_rest.keys().map(|(host, _)| host);
        (self.must, reach.map(|(host, _)| host).chain(rest).collect())
    }

    pub fn step(&mut self, now: Moment, event: TakeEvent) -> Vec<TakeAct> {
        let mut acts = Vec::new();
        match event {
            TakeEvent::Saved(n) => match &self.phase {
                Phase::Saving(waits) if *waits == n => {
                    self.phase = Phase::Closing;
                    self.ask(now, &mut acts);
                }
                Phase::Placing { n: waits, taken } if *waits == n => {
                    acts.push(TakeAct::Taken(taken.clone()));
                    self.phase = Phase::Done;
                }
                _ => {}
            },
            TakeEvent::Closed {
                host,
                generation,
                below,
                head,
                files,
                placed,
            } => {
                if !holds(Rule::ClosedEpoch, below < self.orders.epoch) {
                    let before = |at: &Position| at.epoch < self.orders.epoch;
                    self.told = self.told.max(placed.filter(before));
                    let head = head.filter(before);
                    self.must = self.must.max(head).max(self.told);
                    if let Some(head) = head {
                        self.named.insert(host.clone(), head);
                    }
                    if let Some(files) = files {
                        self.at_rest.insert((host.clone(), generation), files);
                    }
                    self.closed.insert((host, generation));
                }
            }
            TakeEvent::Mark {
                store,
                host,
                generation,
                there,
            } => {
                if there {
                    self.marks.insert((host, generation, store));
                }
            }
            TakeEvent::Gathered {
                n,
                chain,
                highest_run,
            } => {
                if matches!(self.phase, Phase::Gathering(waits) if waits == n) {
                    self.gathered(now, chain, highest_run, &mut acts);
                }
            }
            TakeEvent::Away { n } => {
                if matches!(self.phase, Phase::Gathering(waits) if waits == n) {
                    self.phase = Phase::Waiting;
                }
            }
            TakeEvent::Lease(orders) => self.lease(now, orders, &mut acts),
            TakeEvent::Tick => {}
        }
        self.look(now, &mut acts);
        acts
    }

    fn lease(&mut self, now: Moment, orders: TakeOrders, acts: &mut Vec<TakeAct>) {
        if orders.epoch != self.orders.epoch {
            return;
        }
        let same_stores = orders.stores == self.orders.stores;
        self.orders = orders;
        // What was read without one of these stores may lack something.
        if !same_stores && matches!(self.phase, Phase::Gathering(_) | Phase::Waiting) {
            self.phase = Phase::Closing;
        }
        if matches!(self.phase, Phase::Closing) {
            self.ask(now, acts);
        }
    }

    /// The stores in which an old home may still confirm.
    fn stores(&self) -> Vec<u64> {
        let more = !self.orders.stores.before.is_empty();
        let all = self.orders.stores.all();
        if holds(Rule::AllStores, more) || !more {
            return all.collect();
        }
        all.take(1).collect()
    }

    fn unmarked(&self, old: &OldHome) -> Vec<u64> {
        let seen = |store: &u64| {
            let mark = (old.host.clone(), old.generation, *store);
            self.marks.contains(&mark)
        };
        let mut stores = self.stores();
        stores.retain(|store| !seen(store));
        stores
    }

    fn may_still_confirm(&self, old: &OldHome) -> bool {
        !self.closed.contains(&(old.host.clone(), old.generation))
            && (!old.lost || holds(Rule::MarkBeforeRead, !self.unmarked(old).is_empty()))
    }

    fn look(&mut self, now: Moment, acts: &mut Vec<TakeAct>) {
        let again = now.since(self.tried) >= AGAIN_EVERY;
        match self.phase {
            Phase::Closing => {
                let open = self
                    .orders
                    .from
                    .iter()
                    .any(|old| self.may_still_confirm(old));
                if !holds(Rule::CloseAllHomes, open) {
                    self.gather(now, acts);
                } else if again {
                    self.ask(now, acts);
                }
            }
            Phase::Waiting if again => self.gather(now, acts),
            Phase::Gathering(_) if now.since(self.tried) >= LARGE_LOST_AFTER => {
                self.gather(now, acts);
            }
            _ => {}
        }
    }

    fn ask(&mut self, now: Moment, acts: &mut Vec<TakeAct>) {
        self.tried = now;
        let from = self.orders.from.iter();
        for old in from.filter(|old| self.may_still_confirm(old)) {
            let host = old.host.clone();
            if !old.lost {
                let below = self.orders.epoch;
                acts.push(TakeAct::AskClose { host, below });
                continue;
            }
            for store in self.unmarked(old) {
                acts.push(TakeAct::LookForMark {
                    store,
                    host: host.clone(),
                    generation: old.generation,
                });
            }
        }
    }

    fn gather(&mut self, now: Moment, acts: &mut Vec<TakeAct>) {
        self.tried = now;
        let n = self.numbers.take();
        self.phase = Phase::Gathering(n);
        acts.push(TakeAct::Gather {
            n,
            stores: self.stores(),
        });
    }

    /// What the files here may be older than, although they are of the same run: what a takeover brought to somebody, or
    /// what lies at a closed host that is still there and hands it to the store.
    fn shown(&self) -> Option<Position> {
        let there = self.orders.from.iter().filter(|old| !old.lost);
        let there = there.filter_map(|old| self.named.get(&old.host)).copied();
        there.max().max(self.told)
    }

    /// An old home that is still there, and can have the Space back, has something that is not in this. `own`: the
    /// files here are what counts, and then only a later run is more.
    fn old_has_more(&self, chain: Option<&Chain>, own: Option<OwnFiles>) -> bool {
        let there = self.orders.from.iter().filter(|old| !old.lost);
        let mut there =
            there.filter_map(|old| self.at_rest.get(&(old.host.clone(), old.generation)));
        there.any(|files| match own {
            Some(own) => !own.reach(Some(Position {
                epoch: files.epoch,
                run: files.level,
                k: 0,
            })),
            None => !chain.is_some_and(|chain| has_all_of(&chain.standing, files)),
        })
    }

    fn gathered(
        &mut self,
        now: Moment,
        chain: Option<Box<Chain>>,
        highest_run: Run,
        acts: &mut Vec<TakeAct>,
    ) {
        let chain = chain.map(|chain| Box::new(chain.counting()));
        let head = chain.as_ref().map(|chain| chain.standing.at);
        // Somebody was the home after this epoch already.
        if head.is_some_and(|at| at.epoch >= self.orders.epoch) {
            self.phase = Phase::Done;
            return;
        }
        let must = self
            .must
            .max(chain.as_ref().and_then(|chain| chain.short_of));
        let own_is_last = self.own.is_some_and(|own| own.reach(head));
        let shown = self.shown();
        let is_unsure = self.own.is_some_and(|own| own.may_lack(shown)) && head < shown;
        let own_has_it = own_is_last
            && self.own.is_some_and(|own| own.reach(must))
            && !holds(Rule::OlderFilesShow, is_unsure);
        let short = (head < must && !own_has_it) || {
            let own = self.own.filter(|_| own_is_last);
            let old_has_more = self.old_has_more(chain.as_deref(), own);
            holds(Rule::OldHomeTells, old_has_more)
        };
        if short {
            let since = *self.short_since.get_or_insert(now);
            let is_over = now.since(since) >= BROKEN_AFTER;
            // Never with nothing at all: that would be a new Space.
            let takes_less = self.orders.takes_less && (own_is_last || chain.is_some());
            if !is_over || !takes_less {
                if is_over {
                    self.short_since = None;
                    acts.push(TakeAct::Broken);
                }
                self.phase = Phase::Waiting;
                return;
            }
        }
        self.short_since = None;
        let keep = holds(Rule::OwnDiskCounts, own_is_last);
        let version = chain.as_ref().filter(|_| !keep);
        let version = version.and_then(|chain| chain.standing.version.clone());
        let taken = Taken {
            head: if short { head } else { head.max(must) },
            has_less: short,
            highest_run: highest_run.max(self.own.map_or(0, |own| own.level)),
            version,
            kept_own: keep,
        };
        match chain {
            Some(chain) if !keep => {
                let n = self.numbers.take();
                self.phase = Phase::Placing { n, taken };
                acts.push(TakeAct::Place { n, chain });
            }
            _ => {
                self.phase = Phase::Done;
                acts.push(TakeAct::Taken(taken));
            }
        }
    }
}
