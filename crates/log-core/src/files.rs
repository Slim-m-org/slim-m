// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The uploaded files of a Space, between it and its copier, on the same socket and in the same
//! form as the records. A database goes this way only to the home, while it fetches at its start;
//! what a Space writes always goes as records.

use std::io;

use serde::{Deserialize, Serialize};

use crate::log::part_len;
use crate::{DbFile, FileId, Mark, Millis, Position, Sha256, SpaceId, Version};

/// No `drop` names more.
pub const DROPS_AT_ONCE: usize = 100;

/// Exactly one stored file. The server chooses `at` and saves it before it sends `keep`; it is later
/// than every earlier one of the same file. A repeated `keep` with the same `at` is the same file.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Stored {
    pub file: FileId,
    pub at: Millis,
}

/// Space to copier.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileAsk {
    pub v: Version<1>,
    /// Must fit the user id behind the socket, or the connection ends.
    pub space: SpaceId,
    /// Chosen by the Space, unique among its open asks. The parts of a file carry the one of its ask.
    pub id: u64,
    #[serde(flatten)]
    pub ask: FileSay,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "ask", rename_all = "snake_case")]
pub enum FileSay {
    /// Its bytes follow in parts. Answered with `kept` once it is in the store.
    Keep {
        #[serde(flatten)]
        file: Stored,
        file_len: u64,
        sum: Sha256,
    },
    Part(Part),
    /// Answered with `here` and the bytes in parts, or with `missing`.
    Fetch {
        #[serde(flatten)]
        file: Stored,
    },
    /// One for each file of [`DiskStep::Receive`](crate::DiskStep::Receive) that has a mark. Answered like `fetch`, with one
    /// file that has its log folded in and is exactly as of `mark`, or with `missing`: never with
    /// another state. Who may answer says [`Home::fetches`](crate::Home::fetches).
    Database {
        file: DbFile,
        mark: Mark,
        from: Position,
    },
    /// Answered with `dropped` once the marks are in the store.
    Drop {
        files: Vec<Stored>,
    },
}

/// `len` raw bytes follow.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Part {
    pub offset: u64,
    pub more: bool,
    pub len: u32,
    /// CRC32C of the raw bytes.
    pub crc: u32,
}

impl Part {
    /// How many raw bytes follow, or an error if a reader must not make room for them.
    pub fn part_len(&self) -> io::Result<usize> {
        part_len(self.len)
    }
}

/// Copier to Space.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileAnswer {
    pub v: Version<1>,
    pub id: u64,
    #[serde(flatten)]
    pub answer: FileReply,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "answer", rename_all = "snake_case")]
pub enum FileReply {
    Kept,
    Here {
        file_len: u64,
        sum: Sha256,
    },
    Part(Part),
    Missing,
    Dropped,
    /// What came does not fit its sum, or there is no room for it now.
    Refused {
        /// Only for people to read.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        detail: Option<String>,
    },
}
