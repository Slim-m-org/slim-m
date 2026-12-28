// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The way of a Space's changes to a second place: Space to copier over a Unix socket, copier to
//! copier over TLS, the same messages on both.

use std::collections::BTreeMap;
use std::io;

use serde::{Deserialize, Serialize};

use crate::{DbFile, Epoch, Hex16, HostId, Millis, Position, ServerVersion, SpaceId, Version};

/// No part is longer; a reader refuses it before making room.
pub const PART_LIMIT: u32 = 1 << 20;

/// The state of a database file: the salts of its log, the end of the last whole commit, SQLite's
/// running checksum there. Equal marks mean equal content.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Mark {
    pub log: Hex16,
    pub end: u64,
    pub sum: Hex16,
}

/// Space to copier, and copier to copier. `len` raw bytes follow the head.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LogFrame {
    pub v: Version<1>,
    /// Space to copier: must fit the user id behind the socket, or the connection ends.
    pub space: SpaceId,
    /// The membership this is sent under; 0 between Space and copier.
    pub since: u64,
    pub at: Position,
    pub record: Record,
    /// Everything up to here is confirmed; a copy applies no more than this. Never inside a trial.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub settled: Option<Position>,
    /// Where these bytes belong in the record, and whether more follow.
    pub offset: u64,
    pub more: bool,
    pub len: u32,
    /// CRC32C of the raw bytes.
    pub crc: u32,
    /// The home's clock.
    pub sent: Millis,
}

impl LogFrame {
    /// How many raw bytes follow, or an error if a reader must not make room for them.
    pub fn part_len(&self) -> io::Result<usize> {
        part_len(self.len)
    }
}

pub(crate) fn part_len(len: u32) -> io::Result<usize> {
    if len > PART_LIMIT {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "part too long"));
    }
    Ok(len as usize)
}

/// One change. A kind that the reader does not know is refused and never skipped: this is the one
/// place where "unknown" ends the connection.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Record {
    /// Bytes: SQLite's own frames from `before.end` to `after.end`, or from the start of the log if `after.log` is new.
    Commit {
        file: DbFile,
        before: Mark,
        after: Mark,
    },
    /// Bytes: the whole database file, `file_len` long, then its log from the beginning to `after.end`.
    Base {
        file: DbFile,
        file_len: u64,
        after: Mark,
    },
    Gone {
        file: DbFile,
    },
    /// Bytes: the whole note. The next `start` voids it.
    Note {
        note: Note,
    },
    /// The run exists from here on. Records with a lower `k` in this run come before it.
    Start {
        /// The record this run goes on after; missing when it goes on after nothing.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        after: Option<Position>,
        files: BTreeMap<DbFile, Mark>,
        version: ServerVersion,
        /// This run only tries a version. It counts for nobody until a start that is no trial goes on after it.
        trial: bool,
    },
    /// Nothing new, only `settled`; not stored. Has the position that the next record follows, so
    /// a copy that is not there yet learns that it lacks something.
    Settled,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Note {
    /// `asleep.json`
    Asleep,
    /// `asleep-memory`, a sealed file with what the server keeps in memory.
    Memory,
    /// `asleep-sockets.json`: whose sockets the door holds meanwhile.
    Sockets,
}

impl Note {
    pub const ALL: [Self; 3] = [Self::Sockets, Self::Memory, Self::Asleep];

    /// Its file beside the database.
    pub fn name(self) -> &'static str {
        match self {
            Self::Asleep => "asleep.json",
            Self::Memory => "asleep-memory",
            Self::Sockets => "asleep-sockets.json",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LogAnswer {
    pub v: Version<1>,
    pub space: SpaceId,
    /// The membership of the frames that are answered; the home throws away what is for another one.
    pub since: u64,
    #[serde(flatten)]
    pub reply: LogReply,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "answer", rename_all = "snake_case")]
pub enum LogReply {
    /// Everything up to `through` is forced to disk here.
    Safe {
        through: Position,
        /// The store has a chain up to there. This only frees memory: it confirms nothing before
        /// the home has read its own `closed` mark after it.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        stored: Option<Position>,
        /// Which store `stored` speaks of. A new store has another number, so nobody takes the old one's word for it.
        #[serde(default)]
        store: u64,
    },
    /// A record is missing. Go back to the one after `head`, or to the first one.
    Gap {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        head: Option<Position>,
    },
    /// Someone else is the home now; this Space must confirm nothing any more.
    Fenced {
        /// The lowest epoch that may still speak here. Whoever has this one or a higher one is not meant.
        epoch: Epoch,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        home: Option<HostId>,
    },
    /// No room. Count this copy as gone.
    Full,
    /// Two histories, or the same gap twice without progress. Both states are kept and a person is called.
    Broken {
        /// Only for people to read.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        detail: Option<String>,
    },
}
