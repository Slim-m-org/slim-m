// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The home's side of each copy: what it has, and sending it what it lacks.

use super::{AGAIN_EVERY, Home, HomeAct, Phase, SILENT_AFTER};
use crate::rules::{Rule, holds};
use crate::{Begin, Entry, Head, HostId, LogReply, Moment, OpenReply, Position, Record, Standing};

#[derive(Debug, Clone)]
pub struct Link {
    pub since: u64,
    pub counts: bool,
    /// Forced to disk there.
    pub through: Option<Position>,
    /// Its answer to `asked`; the inner `None` is "nothing".
    pub said: Option<Option<Standing>>,
    /// The question under way, and when it was last put.
    asked: Option<(u64, Moment)>,
    /// It has everything up to the last record that was sent, so the next one follows.
    flows: bool,
    sent: Option<Position>,
    waits_since: Option<Moment>,
    full: bool,
    /// Its last `gap`. The same one again means that sending does not help.
    gap: Option<Option<Position>>,
    tried: Option<Moment>,
}

impl Link {
    pub fn new(since: u64) -> Self {
        Self {
            since,
            counts: false,
            through: None,
            said: None,
            asked: None,
            flows: false,
            sent: None,
            waits_since: None,
            full: false,
            gap: None,
            tried: None,
        }
    }

    pub fn is_new_line(&mut self) {
        self.said = None;
        self.asked = None;
        self.flows = false;
        self.waits_since = None;
        self.gap = None;
    }

    pub fn standing(&self) -> Option<&Standing> {
        self.said.as_ref()?.as_ref()
    }

    /// It may also have said so of a record that it has: then nothing is sent again that could end it.
    fn is_full(&self) -> bool {
        self.full && self.through < self.sent
    }

    fn is_silent(&self, now: Moment) -> bool {
        let waits = self.waits_since;
        waits.is_some_and(|since| now.since(since) >= SILENT_AFTER)
    }
}

impl Home {
    pub(super) fn ask_head(&mut self, now: Moment, host: &HostId, acts: &mut Vec<HomeAct>) {
        let n = self.number();
        if let Some(link) = self.links.get_mut(host)
            && self.up.contains(host)
        {
            link.said = None;
            link.asked = Some((n, now));
            acts.push(HomeAct::AskHead {
                n,
                host: host.clone(),
                since: link.since,
            });
        }
    }

    pub(super) fn head(
        &mut self,
        now: Moment,
        host: &HostId,
        n: u64,
        head: Option<Head>,
        acts: &mut Vec<HomeAct>,
    ) {
        let link = self.links.get_mut(host);
        let Some(link) = link.filter(|link| link.asked.is_some_and(|(asked, _)| asked == n)) else {
            return;
        };
        link.asked = None;
        let standing = head.as_ref().map(Standing::of);
        let at = standing.as_ref().map(|standing| standing.at);
        link.said = Some(standing);
        if holds(
            Rule::NothingIsNothing,
            at.is_none() && link.through.is_some(),
        ) {
            link.through = None;
            acts.push(HomeAct::CopyForgot(host.clone()));
        }
        link.through = link.through.max(at);
        link.full = false;
        if !link.flows {
            self.catch_up(now, host, at, acts);
        }
    }

    pub(super) fn reply(
        &mut self,
        now: Moment,
        host: &HostId,
        since: u64,
        reply: LogReply,
        acts: &mut Vec<HomeAct>,
    ) {
        let Some(link) = self.links.get_mut(host) else {
            return;
        };
        if holds(Rule::Membership, link.since != since) {
            return;
        }
        let mut ask_again = false;
        match reply {
            LogReply::Safe {
                through,
                stored,
                store,
            } => {
                if link.through < Some(through) {
                    link.through = Some(through);
                    link.gap = None;
                    link.full = false;
                    link.waits_since = (link.sent > link.through).then_some(now);
                    let said = link.said.as_ref().and_then(Option::as_ref);
                    let older = said.is_some_and(|it| it.at < through);
                    let planning = matches!(self.phase, Phase::Asked { .. });
                    ask_again = holds(Rule::NotBehind, planning && older);
                }
                let foreign = holds(Rule::StoreNumber, store != self.orders.stores.now);
                if let Some(at) = stored.filter(|_| !foreign)
                    && self.tail.is_stored(at)
                    && !holds(Rule::StoredOnlyFrees, true)
                {
                    self.by_store = self.by_store.max(Some(at));
                }
            }
            LogReply::Gap { head } => {
                let again = link.gap == Some(head);
                link.gap = Some(head);
                if again {
                    self.say_it_lacks(now, host, acts);
                } else {
                    self.catch_up(now, host, head, acts);
                }
            }
            LogReply::Fenced { epoch, .. } if epoch > self.orders.epoch => self.fence(acts),
            LogReply::Fenced { .. } => {}
            LogReply::Full => {
                link.full = true;
                link.flows = false;
                link.tried = Some(now);
            }
            LogReply::Broken { .. } if link.counts => {
                acts.push(HomeAct::ToSpace(OpenReply::Broken));
            }
            LogReply::Broken { .. } => link.flows = false,
        }
        if ask_again {
            self.ask_head(now, host, acts);
        }
    }

    /// Everything behind `head`, or word that something is missing which only the store has.
    fn catch_up(
        &mut self,
        now: Moment,
        host: &HostId,
        head: Option<Position>,
        acts: &mut Vec<HomeAct>,
    ) {
        let behind = self.tail.behind(head).next();
        let new_run = behind.is_some_and(|entry| entry.at.k == 0);
        let fits = match self.tail.begin() {
            Begin::Root => true,
            Begin::Nowhere => self.tail.is_empty(),
            Begin::After(begin) => {
                let held = head.is_some_and(|at| self.tail.follows(at));
                held || (new_run && head >= Some(begin))
            }
        };
        if !fits {
            return self.say_it_lacks(now, host, acts);
        }
        let whole =
            self.tail.begin() == Begin::Root && head.is_none_or(|at| !self.tail.follows(at));
        let head = head.filter(|_| !whole || new_run);
        let mut entries: Vec<Entry> = self.tail.behind(head).cloned().collect();
        entries.extend(self.walk.opening().iter().cloned());
        let last = self.walk.last();
        let Some(link) = self.links.get_mut(host) else {
            return;
        };
        // It holds everything but has not said that it is safe, or that word was lost: this asks for it.
        if let Some(last) = last.filter(|_| entries.is_empty() && link.through < last) {
            entries.push(settled(last, self.counted));
        }
        link.tried = Some(now);
        link.flows = true;
        if let Some(last) = entries.last() {
            link.sent = Some(last.at);
            link.waits_since = Some(now);
            let since = link.since;
            let host = host.clone();
            acts.push(HomeAct::Send {
                host,
                since,
                entries,
            });
        }
    }

    fn say_it_lacks(&mut self, now: Moment, host: &HostId, acts: &mut Vec<HomeAct>) {
        let at = self.walk.last();
        if let (Some(link), Some(at)) = (self.links.get_mut(host), at) {
            link.tried = Some(now);
            link.flows = false;
            link.gap = None;
            let entries = vec![settled(at, self.counted)];
            acts.push(HomeAct::Send {
                host: host.clone(),
                since: link.since,
                entries,
            });
        }
    }

    pub(super) fn pass_on(&mut self, now: Moment, entry: &Entry, acts: &mut Vec<HomeAct>) {
        for (host, link) in self.links.iter_mut().filter(|(_, link)| link.flows) {
            link.sent = Some(entry.at);
            link.waits_since.get_or_insert(now);
            let mut entry = entry.clone();
            entry.settled = self.counted;
            acts.push(HomeAct::Send {
                host: host.clone(),
                since: link.since,
                entries: vec![entry],
            });
        }
        self.told = self.confirmed;
        self.told_at = now;
    }

    /// Whoever was not a copy yet when it was asked did not hear it, and the line may stay up for ever.
    fn ask_again(&mut self, now: Moment, acts: &mut Vec<HomeAct>) {
        for (host, link) in self
            .links
            .iter_mut()
            .filter(|(host, _)| self.up.contains(*host))
        {
            let Some((n, at)) = &mut link.asked else {
                continue;
            };
            if holds(Rule::AskedAgain, now.since(*at) >= AGAIN_EVERY) {
                *at = now;
                acts.push(HomeAct::AskHead {
                    n: *n,
                    host: host.clone(),
                    since: link.since,
                });
            }
        }
    }

    pub(super) fn tend_links(&mut self, now: Moment, acts: &mut Vec<HomeAct>) {
        self.ask_again(now, acts);
        let late =
            |since: Option<Moment>| since.is_none_or(|since| now.since(since) >= AGAIN_EVERY);
        let stuck = |link: &Link| {
            let nothing_comes = link.is_silent(now) && late(link.waits_since);
            link.said.is_some() && (!link.flows || nothing_comes) && late(link.tried)
        };
        let stuck: Vec<_> = self.links.iter().filter(|(_, link)| stuck(link)).collect();
        let stuck: Vec<_> = stuck
            .iter()
            .map(|(host, link)| ((*host).clone(), link.through))
            .collect();
        for (host, through) in stuck {
            self.catch_up(now, &host, through, acts);
        }
        let Some(at) = self.walk.last() else { return };
        if self.told < self.confirmed && late(Some(self.told_at)) {
            self.told = self.confirmed;
            self.told_at = now;
            for (host, link) in self.links.iter().filter(|(_, link)| link.flows) {
                acts.push(HomeAct::Send {
                    host: host.clone(),
                    since: link.since,
                    entries: vec![settled(at, self.counted)],
                });
            }
        }
    }

    /// Whether this copy takes part: it can be reached, follows, has room and answers in time.
    fn works(&self, now: Moment, host: &HostId, link: &Link) -> bool {
        self.up.contains(host) && link.flows && !link.is_full() && !link.is_silent(now)
    }

    /// Copies count, and each of them takes part.
    pub(super) fn copies_do_it(&self, now: Moment) -> bool {
        let mut counting = self.links.iter().filter(|(_, link)| link.counts).peekable();
        counting.peek().is_some() && counting.all(|(host, link)| self.works(now, host, link))
    }

    /// A copy that takes part puts into the store what it has, so a beginning will come from there.
    pub(super) fn a_copy_will_store(&self, now: Moment) -> bool {
        let mut links = self.links.iter();
        links.any(|(host, link)| link.counts && self.works(now, host, link))
    }
}

fn settled(at: Position, settled: Option<Position>) -> Entry {
    Entry {
        at,
        record: Record::Settled,
        len: 0,
        settled,
    }
}
