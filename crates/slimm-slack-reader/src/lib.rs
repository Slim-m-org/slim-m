// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The export file of a Slack workspace, read into an index on disk and handed over through the
//! same [`Source`](slimm_discord_reader::Source) a Discord server is read through. Nothing here
//! knows the store of a Space, and nothing here asks Slack for anything but files and pictures.
//!
//! docs/slack-import.md says what becomes of everything in an export.

mod blocks;
mod elements;
mod emoji;
mod export;
mod held;
mod index;
mod message;
mod numbers;
mod roster;
mod source;
mod summary;
mod words;
mod zip;

use std::fmt;

pub use export::{Reading, read};
pub use held::Held;
pub use index::IndexPlace;
pub use message::own_emoji;
pub use numbers::{TIMELESS, person as person_number, workspace as workspace_number};
pub use roster::{NOT_STATED, WORKSPACE};
pub use source::{Origins, SlackSource};
pub use summary::Summary;
pub use words::plain;

/// Why a file cannot be read as an export, in words for whoever chose it.
#[derive(Debug)]
pub enum Broken {
    NoZip,
    NoExport,
    Locked,
    Packing,
    /// It would unpack to far more than it can hold.
    Bomb,
    TooMany,
    /// The disk of this server is nearly full.
    NoRoom,
    Io(std::io::Error),
    Index(sqlx::Error),
}

impl fmt::Display for Broken {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::NoZip => "this is not a whole zip file; download the export again",
            Self::NoExport => {
                "this zip file is no Slack export: users.json and channels.json are missing"
            }
            Self::Locked => "this zip file has a password; choose the one Slack gave you",
            Self::Packing => {
                "this zip file is packed in an unusual way; choose the one Slack gave you"
            }
            Self::Bomb => "this zip file holds far more than a real export does",
            Self::TooMany => "this export has more files than this server can read",
            Self::NoRoom => "this server's disk is nearly full",
            Self::Io(_) | Self::Index(_) => "this server had a problem; its log says more",
        })
    }
}

impl std::error::Error for Broken {}

impl From<std::io::Error> for Broken {
    fn from(err: std::io::Error) -> Self {
        match err.kind() {
            std::io::ErrorKind::UnexpectedEof | std::io::ErrorKind::InvalidData => Self::NoZip,
            std::io::ErrorKind::StorageFull => Self::NoRoom,
            _ => Self::Io(err),
        }
    }
}

impl From<sqlx::Error> for Broken {
    fn from(err: sqlx::Error) -> Self {
        Self::Index(err)
    }
}
