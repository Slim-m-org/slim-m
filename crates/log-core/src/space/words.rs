// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a Space's machine hears and what it asks for.

use std::collections::{BTreeMap, BTreeSet};

use crate::{
    DbFile, Epoch, FileAtHome, LogReply, Mark, Note, Open, OpenReply, Position, Record, Run,
    ServerVersion, SpaceId,
};

/// Who runs, and what the disk said before anything was opened. The marks count only after a sync.
#[derive(Debug, Clone)]
pub struct RunStart {
    pub space: SpaceId,
    pub epoch: Epoch,
    pub run: Run,
    pub version: ServerVersion,
    /// This run only tries its version.
    pub trial: bool,
    /// The marks of the second files, for a trial.
    pub before_trial: Option<BTreeMap<DbFile, Mark>>,
    /// The last run that was level here, 0 for none.
    pub level: Run,
    /// `None` if nothing is known about them, or if their level note is lower than the one the
    /// supervisor has outside the folder: then somebody put back an older folder.
    pub files: Option<BTreeMap<DbFile, FileAtHome>>,
    /// The notes of deletions, see [`Open::gone`]. One that is later than the `follows_at` of a
    /// file that is still there means that its deletion was cut off: finish it first.
    pub gone: BTreeMap<DbFile, Position>,
    /// See [`Open::missing`].
    pub missing: BTreeSet<DbFile>,
}

#[derive(Debug, Clone)]
pub enum SpaceEvent {
    /// The copier can be reached, for the first time or again.
    Connected,
    Lost,
    Opening(OpenReply),
    Reply(LogReply),
    /// Step `n` is on disk.
    Saved(u64),
    /// SQLite made a commit. It may be sent before it is forced to the disk here, but its writer goes
    /// on only when both are done: the sync and [`SpaceAct::LetGo`].
    Commit {
        file: DbFile,
        before: Mark,
        after: Mark,
    },
    /// A database that is new.
    Base {
        file: DbFile,
        file_len: u64,
        after: Mark,
    },
    /// Before a database is deleted. The answer is [`SpaceAct::Send`]: note the deletion with that
    /// position in the folder and force it to disk, then send; delete it after [`SpaceAct::LetGo`].
    Gone {
        file: DbFile,
    },
    /// Nothing is under way any more; these notes lie beside the databases.
    Sleep {
        notes: Vec<Note>,
    },
    /// SQLite gives back its write lock, and this is the end of the log that it shows to others.
    Unlocked {
        file: DbFile,
        shown: Mark,
    },
    /// The disk did not take a write or a sync of a log. What the system still shows of the files may not be on it.
    DiskFailed,
    Tick {
        /// A request that changes something is under way.
        busy: bool,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SpaceAct {
    Open(Open),
    /// Send this record with its bytes, in parts if it is long.
    Send {
        at: Position,
        record: Record,
    },
    /// Do this step for these files, force it to disk, then say `Saved(n)`.
    Disk {
        n: u64,
        step: DiskStep,
    },
    /// Open the databases and answer what changes nothing. Whoever wants to write waits for `Serve`,
    /// or everybody waits for it.
    Read,
    /// Open the databases and take requests.
    Serve,
    /// This record is confirmed: let its writer go on.
    LetGo(Position),
    /// Refuse new requests that change something before they touch the database, or no longer.
    Refuse(bool),
    /// All notes are safe: say `sleep: true`.
    Asleep,
    End(Why),
}

/// In this order a fetch can be cut off anywhere. A missing mark means that the file goes away.
/// What was set aside stays until the next level, but once the note is cleared only a person reads it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DiskStep {
    /// Whoever finds this note at the start undoes the fetch: what was set aside goes back in its
    /// place with its notes, and what was received goes away.
    NoteFetching,
    /// Move old databases and logs aside, or SQLite would play an old log into a new file.
    SetAside(BTreeMap<DbFile, Option<Mark>>),
    /// Ask for each with [`FileSay::Database`](crate::FileSay::Database), receive under another name, sync, rename, sync the folder.
    /// If one does not come, or the line is lost, end the process: the next start undoes the fetch.
    Receive {
        from: Position,
        files: BTreeMap<DbFile, Option<Mark>>,
    },
    /// Beside each file: its mark, and that no log follows it yet.
    SaveMarks {
        from: Position,
        files: BTreeMap<DbFile, Option<Mark>>,
    },
    ClearNote,
    /// This run was level, with this version and these databases; all of it goes into one note in
    /// the folder, and then run and version into one outside of it. What was set aside, the second files, a `trial` note and the notes of
    /// deletions can go now.
    Level {
        run: Run,
        version: ServerVersion,
        files: BTreeSet<DbFile>,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Why {
    /// Someone else is the home.
    Fenced,
    /// The next start names every database as [`crate::Trust::Touched`]: what the system shows of
    /// them may not be on the disk, and a second sync may say yes without writing it.
    DiskFailed,
    /// SQLite calls a commit failed that is already on its way.
    NotShown,
    /// The next run brings a `base`.
    Rebase,
    /// The old version has to run before this one can be tried.
    OldFirst,
    /// The copier needs a record that is gone here, or planned anew.
    StartAgain,
    /// A person has to look at it.
    Broken,
}
