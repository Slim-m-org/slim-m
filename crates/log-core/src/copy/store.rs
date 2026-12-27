// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A copy and the store: putting there what is new, and filling a hole from there.

use super::{AGAIN_EVERY, Applying, COPY_PUT_EVERY, Copy, CopyAct, LARGE_LOST_AFTER, LOST_AFTER};
use crate::{Begin, Chain, Entry, LogReply, Millis, Moment, Position, StoreHas, StoreSays};

#[derive(Debug, Clone, Default)]
pub struct Upload {
    reading: Option<(u64, Moment)>,
    read_at: Option<Moment>,
    put: Option<(u64, Position, Moment)>,
    /// What is on its way is a whole state.
    puts_state: bool,
    put_at: Option<Moment>,
    /// The store was asked and has nothing that leads up to what is kept here.
    lacks_beginning: bool,
}

fn over(since: Option<Moment>, limit: Millis, now: Moment) -> bool {
    since.is_none_or(|since| now.since(since) >= limit)
}

impl Copy {
    pub(super) fn store_says(&mut self, n: u64, says: StoreSays, acts: &mut Vec<CopyAct>) {
        if self
            .upload
            .reading
            .take_if(|(waits, _)| *waits == n)
            .is_none()
        {
            return;
        }
        let StoreSays::Has(StoreHas { now, all }) = says else {
            return;
        };
        self.upload.lacks_beginning = true;
        let begin = match self.tail.begin() {
            Begin::After(at) => Some(at),
            _ => None,
        };
        let kept = self.tail.entries().map(|entry| entry.at);
        let holds = |at: &Position| now.as_ref().is_some_and(|chain| chain.holds(*at));
        let both = begin.into_iter().chain(kept).rfind(holds);
        if let Some(at) = both {
            self.tail.is_stored(at);
            self.upload.lacks_beginning = false;
        }
        let Some(chain) = all else { return };
        let idle = self.applying.is_none() && self.writing.is_none() && self.waiting.is_empty();
        if self.lacks && idle && Some(chain.standing.at) > self.walk.at() {
            let n = self.number();
            self.applying = Some(Applying::Adopting {
                n,
                chain: chain.clone(),
                stored: holds(&chain.standing.at),
            });
            acts.push(CopyAct::Adopt { n, chain });
        }
    }

    pub(super) fn adopted(&mut self, chain: Chain, in_store: bool, acts: &mut Vec<CopyAct>) {
        let stored = chain.standing.at;
        self.applied = chain.base.clone();
        self.ordered = self.applied.as_ref().map(|state| state.at);
        self.stand_on(chain);
        if in_store {
            self.tail.is_stored(stored);
        }
        self.lacks = false;
        self.gap = true;
        acts.extend(self.safe_reply());
        let head = self.walk.last();
        acts.push(CopyAct::Reply(LogReply::Gap { head }));
    }

    pub(super) fn put_ended(&mut self, n: u64, done: bool, acts: &mut Vec<CopyAct>) {
        if let Some((_, at, _)) = self.upload.put.take_if(|(waits, ..)| *waits == n)
            && done
            && self.tail.is_stored(at)
        {
            self.upload.lacks_beginning = false;
            acts.extend(self.safe_reply());
        }
    }

    pub(super) fn tend_store(&mut self, now: Moment, acts: &mut Vec<CopyAct>) {
        let upload = &mut self.upload;
        upload
            .reading
            .take_if(|(_, at)| over(Some(*at), LARGE_LOST_AFTER, now));
        let lost_after = match upload.puts_state {
            true => LARGE_LOST_AFTER,
            false => LOST_AFTER,
        };
        upload
            .put
            .take_if(|(.., at)| over(Some(*at), lost_after, now));
        let needs_look = !self.tail.has_beginning() && self.tail.begin() != Begin::Nowhere;
        let look = self.lacks || (needs_look && !self.upload.lacks_beginning);
        if look && self.upload.reading.is_none() && over(self.upload.read_at, AGAIN_EVERY, now) {
            let n = self.number();
            self.upload.read_at = Some(now);
            self.upload.reading = Some((n, now));
            acts.push(CopyAct::ReadStore {
                n,
                stores: self.stores.clone(),
            });
        }
        if self.upload.put.is_some() || !over(self.upload.put_at, COPY_PUT_EVERY, now) {
            return;
        }
        if needs_look {
            self.put_state(now, acts);
            return;
        }
        let Some(safe) = self.safe.filter(|safe| Some(*safe) > self.tail.stored()) else {
            return;
        };
        let new = self.tail.behind(self.tail.stored());
        let entries: Vec<Entry> = new.take_while(|entry| entry.at <= safe).cloned().collect();
        if let Some(last) = entries.last() {
            let n = self.number();
            self.upload.put = Some((n, last.at, now));
            self.upload.puts_state = false;
            self.upload.put_at = Some(now);
            acts.push(CopyAct::Put {
                n,
                store: self.stores.now,
                entries,
            });
        }
    }

    /// The store has nothing that leads up to here, so it gets a whole state.
    fn put_state(&mut self, now: Moment, acts: &mut Vec<CopyAct>) {
        let state = self.applied.clone();
        let fits = |at| self.tail.begin() == Begin::After(at) || self.tail.follows(at);
        let state = state.filter(|it| self.upload.lacks_beginning && fits(it.at));
        if let Some(state) = state.filter(|_| self.is_clean()) {
            let (n, state) = (self.number(), Box::new(state));
            self.upload.put = Some((n, state.at, now));
            self.upload.puts_state = true;
            self.upload.put_at = Some(now);
            acts.push(CopyAct::PutState {
                n,
                store: self.stores.now,
                state,
            });
        }
    }
}
