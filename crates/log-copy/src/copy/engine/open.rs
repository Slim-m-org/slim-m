// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The start of a home.

use std::collections::VecDeque;
use std::io::{self, Write};
use std::os::unix::net::UnixStream;

use log_core::{CopyEvent, CopyPlace, Epoch, Home, HomeEvent, Open, OpenReply, Orders, TAIL_LIMIT};

use super::{Engine, SINCE, Word, copy_host, is_caller, opening, stores};
use crate::copy::databases::{Databases, Lease};

impl Engine {
    /// Gives out the leases too: a higher epoch is a new lease, and the old home is over.
    pub(super) fn open(&mut self, caller: u64, open: Open, to: UnixStream) -> io::Result<()> {
        let space = open.space.clone();
        if !self.spaces.contains_key(&space) {
            self.recover(space.clone(), Vec::new())?;
        }
        let now = self.now();
        let Some(one) = self.spaces.get_mut(&space) else {
            return Ok(());
        };
        let highest = one.copy.reach().highest_run;
        let old_run = if open.going_on.is_some() {
            open.run < highest
        } else {
            open.epoch == one.lease.epoch && open.run <= highest
        };
        if open.epoch < one.lease.epoch || old_run {
            let epoch = one.lease.epoch;
            let reply = OpenReply::Fenced { epoch, home: None };
            return (&to).write_all(&opening(reply)?);
        }
        // After a fetch the same start asks once more.
        if !self
            .spaces
            .get(&space)
            .is_some_and(|one| is_caller(one, caller))
        {
            self.hang_up(&space);
        }
        let Some(one) = self.spaces.get_mut(&space) else {
            return Ok(());
        };
        one.caller = Some((caller, to));
        one.level = false;
        if open.epoch > one.lease.epoch {
            // First closed, on the disk, and only then looked at.
            let taken = one.copy.reach().safe;
            let epoch = open.epoch;
            let lease = Lease {
                epoch,
                taken,
                ..Lease::default()
            };
            Databases::of(&self.folder, &space)?.save_lease(lease)?;
            one.lease = lease;
            one.home = None;
            let below = Epoch(epoch.0.saturating_sub(1));
            self.say(&space, Word::Copy(CopyEvent::Closed(below)));
        }
        let mut words = VecDeque::new();
        if let Some(one) = self.spaces.get_mut(&space).filter(|one| one.home.is_none()) {
            let orders = Orders {
                epoch: one.lease.epoch,
                change: 1,
                stores: stores(),
                copies: vec![CopyPlace {
                    host: copy_host(),
                    since: SINCE,
                    counts: true,
                }],
            };
            let taken = one.lease.taken;
            let store_has_all = one.lease.store_has_all;
            let (home, acts) =
                Home::new(now, &self.numbers, orders, taken, store_has_all, TAIL_LIMIT);
            one.home = Some(home);
            words.extend(self.home_acts(&space, acts));
            words.push_back(Word::Home(HomeEvent::Up(copy_host())));
        }
        words.push_back(Word::Home(HomeEvent::Open(open)));
        for word in words {
            self.say(&space, word);
        }
        Ok(())
    }
}
