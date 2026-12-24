// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the home's copier hears about one Space, and what it asks for.

use std::collections::BTreeMap;

use crate::{
    Chain, DbFile, Entry, Head, HostId, LogReply, Mark, Obeys, Open, OpenReply, Orders, Position,
    Run, Stores,
};

#[derive(Debug, Clone)]
pub enum HomeEvent {
    /// The newest lease of this Space. It is saved already.
    Orders(Orders),
    Up(HostId),
    Down(HostId),
    /// The answer to [`HomeAct::AskHead`]; `None` is an answer too.
    Head {
        n: u64,
        host: HostId,
        head: Option<Head>,
    },
    Reply {
        host: HostId,
        since: u64,
        reply: LogReply,
    },
    Open(Open),
    Record(Entry),
    /// The Space's process is gone, and with it the connection.
    SpaceGone,
    /// No process runs, and this lies on the disk: the last level run and the marks.
    AtRest {
        level: Run,
        files: BTreeMap<DbFile, Mark>,
    },
    Store {
        n: u64,
        says: StoreSays,
    },
    /// The put is over: the store said yes, or nobody knows.
    Put {
        n: u64,
        done: bool,
    },
    /// `None`: the store could not be asked, or its `ready` is not there.
    Mark {
        n: u64,
        there: Option<bool>,
    },
    /// The note with this number is on disk.
    Noted(u64),
    Tick,
}

#[derive(Debug, Clone)]
pub enum StoreSays {
    /// Could not be asked, or its `ready` is not there: then it was emptied, and silence about
    /// something would be taken for "that never was".
    Away,
    Has(StoreHas),
}

/// Made with [`crate::Heap::chain`] from what all writers of this Space put there.
#[derive(Debug, Clone, Default)]
pub struct StoreHas {
    /// In the store that confirms, taken alone.
    pub now: Option<Box<Chain>>,
    /// In all stores of the lease together; the same if there is only one.
    pub all: Option<Box<Chain>>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HomeAct {
    ToSpace(OpenReply),
    Reply(LogReply),
    AskHead {
        n: u64,
        host: HostId,
        since: u64,
    },
    /// Send these records with their bytes, in this order.
    Send {
        host: HostId,
        since: u64,
        entries: Vec<Entry>,
    },
    ReadStore {
        n: u64,
        /// The stores that are meant, also if others are in the lease by now.
        stores: Stores,
    },
    /// One segment with these records, which can be joined with those of other Spaces.
    Put {
        n: u64,
        store: u64,
        entries: Vec<Entry>,
    },
    /// Read this host's own `closed` mark, and then `ready`. The read must begin after this was asked.
    ReadMark {
        n: u64,
        store: u64,
    },
    /// This copy said that it has nothing, and it had something: its disk was emptied. A person has to know.
    CopyForgot(HostId),
    /// The files here are exactly what the second place has, and yet something that was known came
    /// after that. It goes on, for that can have been a note; a person has to know, for it can also
    /// be a commit, with an older folder of the same run put back and a place that lost its end.
    BothOlder {
        at: Position,
        known: Position,
    },
    /// Force this note to disk outside the Space's folder, the ones with a higher number later, and
    /// say `Noted(n)`: the store has everything that was confirmed, or else every copy that counts has.
    NoteWho {
        n: u64,
        store: bool,
    },
    /// The bytes up to here are not needed any more.
    Drop(Position),
    Obeys(Obeys),
    /// Someone else is the home, or this whole host was declared lost: end the process.
    EndSpace,
    /// The Space sleeps and nobody can tell whether the second place has all of it: start it once.
    Wake,
}
