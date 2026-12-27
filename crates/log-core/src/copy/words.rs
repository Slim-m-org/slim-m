// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a copy hears about one Space, and what it asks for.

use crate::{
    Chain, Entry, Epoch, Head, Heap, LogReply, Position, Run, Standing, StoreSays, Stores,
};

/// What a copy finds on its disk after a restart.
#[derive(Debug, Clone, Default)]
pub struct CopyDisk {
    /// The state of its databases. If an `Apply` was cut off, it was finished before, see [`CopyDisk::unfinished`].
    pub applied: Option<Standing>,
    /// Every whole record in the journal, in any order.
    pub journal: Vec<Entry>,
    /// The highest epoch that was closed here, 0 for none.
    pub closed: Epoch,
}

impl CopyDisk {
    /// What an `Apply` up to `to` that was cut off has to write once more, and the state to note
    /// behind it. The records say where their bytes belong, so doing it twice does no harm.
    /// `None`: it was finished already, or records are missing.
    pub fn unfinished(&self, to: Position) -> Option<(Vec<Entry>, Box<Standing>)> {
        if self.applied.as_ref().is_some_and(|state| state.at >= to) {
            return None;
        }
        let mut heap = Heap::default();
        self.applied
            .iter()
            .for_each(|it| heap.add_state(it.clone()));
        let upto = self.journal.iter().filter(|entry| entry.at <= to);
        upto.for_each(|entry| heap.add(entry.clone()));
        let chain = heap.chain().filter(|chain| chain.standing.at == to)?;
        Some((chain.path, Box::new(chain.standing)))
    }
}

#[derive(Debug, Clone)]
pub enum CopyEvent {
    /// Control's word: from now on under this membership, with these stores.
    Follow {
        since: u64,
        stores: Stores,
    },
    AskHead {
        since: u64,
    },
    /// The bytes of a record are at hand until [`CopyAct::Write`] was done or it was refused.
    Record {
        since: u64,
        entry: Entry,
    },
    /// Everything of step `n` is forced to disk.
    Saved(u64),
    /// Step `n` failed, for want of room or otherwise. What of it is on the disk is not known.
    Failed(u64),
    /// This epoch and every lower one is over. Saved already.
    Closed(Epoch),
    Store {
        n: u64,
        says: StoreSays,
    },
    Put {
        n: u64,
        done: bool,
    },
    Tick,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CopyAct {
    Head(Option<Head>),
    Reply(LogReply),
    /// Add these to the journal and force it to disk, then say `Saved(n)`. One such step at a time.
    Write {
        n: u64,
        entries: Vec<Entry>,
    },
    /// First note "on the way to `state.at`" and force it to disk. Then write these into the databases,
    /// force them to disk, and note `state` in place of the first note. A `start` after nothing
    /// first takes away every file that it does not name.
    ///
    /// Whoever finds the first note at a start, or drops this machine with such a step under way,
    /// finishes it before anything here is read, see [`CopyDisk::unfinished`].
    Apply {
        n: u64,
        entries: Vec<Entry>,
        state: Box<Standing>,
    },
    /// Put this chain in the place of databases and journal, at once or not at all.
    Adopt {
        n: u64,
        chain: Box<Chain>,
    },
    /// These records of the journal are not needed any more.
    Drop(Position),
    ReadStore {
        n: u64,
        /// The stores that are meant, also if others are in the lease by now.
        stores: Stores,
    },
    Put {
        n: u64,
        store: u64,
        entries: Vec<Entry>,
    },
    /// The databases as they are now, as one whole state.
    PutState {
        n: u64,
        store: u64,
        state: Box<Standing>,
    },
}

/// How far a copy is, for whoever watches it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CopyReach {
    pub safe: Option<Position>,
    pub applied: Option<Position>,
    pub highest_run: Run,
}
