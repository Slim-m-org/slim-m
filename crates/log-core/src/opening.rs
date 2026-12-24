// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How a Space and the copier of its host find out what the second place lacks, on the same
//! socket and in the same form as the records, before the first of them.

use std::collections::{BTreeMap, BTreeSet};

use serde::{Deserialize, Serialize};

use crate::{
    DbFile, Epoch, FileAnswer, FileAsk, HostId, LogAnswer, LogFrame, Mark, Position, Run,
    ServerVersion, SpaceId, Version,
};

/// Space to copier, first on every connection.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Open {
    pub v: Version<1>,
    pub space: SpaceId,
    pub epoch: Epoch,
    pub run: Run,
    /// The last run that was level, 0 for none.
    pub level: Run,
    /// Missing: a fetch was cut off, and what lies at home counts for nothing.
    ///
    /// A database is named here only if file, log and note are all there. One that is not named was
    /// deleted only if `gone` says so. If reading a file fails for any reason, it is missing, not deleted.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub files: Option<BTreeMap<DbFile, FileAtHome>>,
    /// Databases that were deleted since the last level run, each with the position of its `gone`
    /// record. The note is on disk before that record is sent. Without it a missing database is fetched.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub gone: BTreeMap<DbFile, Position>,
    /// Named by the level note, but the file, its log or its note is not there, and no note says that
    /// it was deleted. They are fetched; nobody begins anew without them. A new database is named
    /// there before anybody hears that something in it is confirmed: one that is not was nobody's loss.
    #[serde(default, skip_serializing_if = "BTreeSet::is_empty")]
    pub missing: BTreeSet<DbFile>,
    /// Set when only the copier restarted: the Space is level and repeats its waiting records from here.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub going_on: Option<Position>,
    /// The `start` of this run will say the same.
    pub trial: bool,
    /// Only for a trial: the marks of the second files, so of the state to go back to.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub before_trial: Option<BTreeMap<DbFile, Mark>>,
    /// Of the program that opens. A trial's head is offered only to the same version.
    pub version: ServerVersion,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileAtHome {
    pub mark: Mark,
    /// The present log began after this mark of the log before it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub log_follows: Option<Mark>,
    /// The last confirmed record when the present log began, also for a new database. Of two logs it tells which one is later.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub follows_at: Option<Position>,
    pub trust: Trust,
}

/// How far the note beside a database can be believed.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Trust {
    Whole,
    /// Size or time of the database is not the noted one: after a power cut, or because another
    /// program was here. It is fetched, unless nobody has anything as late: then it is sent whole.
    Touched,
    /// A `trial` note of another version lies beside it, and there is no second file. Always fetched, never sent.
    Unproven,
}

/// Copier to Space: `plan` answers `open`; the others can come at any later moment too.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct OpenAnswer {
    pub v: Version<1>,
    #[serde(flatten)]
    pub reply: OpenReply,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "answer", rename_all = "snake_case")]
pub enum OpenReply {
    Plan {
        /// What the `start` of this run goes on after.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        after: Option<Position>,
        files: BTreeMap<DbFile, FilePlan>,
    },
    /// The `start` is safe: the Space may open its databases.
    Level,
    /// Neither copy nor store can be reached: refuse writes early.
    NoPlace,
    /// One of them can be reached again.
    PlaceAgain,
    /// End and start again with a `base`: at once if a commit waits, otherwise at the first moment
    /// without an open request that changes something, at the latest after 30 s.
    Rebase,
    /// A trial cannot begin: the second place lacks something of the state before it, which would
    /// then count only if the trial is proven. The old version has to run once first.
    OldFirst,
    /// Someone else is the home now.
    Fenced {
        epoch: Epoch,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        home: Option<HostId>,
    },
    /// For a Space that pays for no second place: until then, on the clock that also runs while the
    /// machine is suspended, a commit is answered once it is on the disk here. It goes to the store as
    /// always, a moment later. Said again and again while this host is not closed; 0 ends it.
    Alone { until_boot_ms: u64 },
    /// Home and second place have histories that do not fit. Both are kept and a person is called.
    Broken,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "plan", rename_all = "snake_case")]
pub enum FilePlan {
    Keep,
    /// The Space first checks that its log really has a commit that ends with this mark; if not, it
    /// sends the whole database instead.
    SendFrom {
        mark: Mark,
    },
    /// If it is [`Trust::Touched`], the Space first writes it into a new file, syncs that and puts it
    /// in the place of the old one: what it reads may only be in the memory of the system.
    SendWhole,
    /// Given only when every counting copy has answered; without that `no_place`.
    Fetch {
        mark: Mark,
    },
    /// The second place no longer has this file, so it goes here too.
    Remove,
    /// It was deleted here, and the second place does not know yet. Never for the main database.
    SendGone,
}

/// Whatever a Space sends to its copier. Raw bytes follow a `LogFrame` and a part of a file.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum SpaceToCopier {
    Log(LogFrame),
    Open(Open),
    File(FileAsk),
}

/// Whatever a copier sends to a Space. Raw bytes follow a part of a file.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum CopierToSpace {
    Log(LogAnswer),
    Open(OpenAnswer),
    File(FileAnswer),
}
