// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whether the sealed copy already stored under a content name still holds the content, judged
//! before a write of the same content, so an intact copy is kept and a damaged one replaced.
//!
//! The first check is the backup's own: the file's size and sha256 against its ledger row. It
//! needs no key, so it also guards a copy sealed under a key this process does not have, and it
//! costs one hash of the file. Only when the row cannot vouch for the file this key names is the
//! file opened (every chunk authenticated, and a content-addressed one hashed back to its name),
//! so a missing or stale row is re-derived from a file that still opens rather than the file
//! being sealed again under a new salt.

use std::io;
use std::path::PathBuf;
use std::sync::Arc;

use super::blob_ledger::Placement;
use super::blob_store::{holds_placement, opens_whole, placement_of};
use super::sealed_blob::BlobKeys;

/// What a write should do with the copy already stored.
#[derive(Debug)]
pub(super) enum Stored {
    /// Nothing stored holds the content: the fresh copy goes in.
    Replace,
    /// A stored copy holds the content: the fresh one is dropped. `record` re-derives a row that
    /// did not vouch for the kept file; `named_here` says the copy is under this key's name, so a
    /// plain twin of it can go.
    Keep {
        record: Option<Placement>,
        named_here: bool,
    },
}

/// The content's sealed copies as this write sees them.
pub(super) struct Existing {
    pub dir: PathBuf,
    /// The content's ledger row, if it has one.
    pub row: Option<Placement>,
    /// The name this process's keys give the content, when it has keys.
    pub keyed: Option<String>,
    pub keys: Option<Arc<BlobKeys>>,
    /// The sha256 the plaintext hashes to, for a content-addressed blob.
    pub sha256: Option<[u8; 32]>,
}

impl Existing {
    pub(super) fn judge(self) -> io::Result<Stored> {
        if let Some(row) = &self.row {
            let named_here = self.keyed.as_deref() == Some(row.stored_name.as_str());
            let other_key = self.keyed.is_some() && !named_here;
            match holds_placement(&self.dir.join(&row.stored_name), row) {
                Some(true) => return Ok(keep(None, named_here)),
                Some(false) if other_key => return Ok(keep(None, false)),
                _ => {}
            }
        }
        if let (Some(keyed), Some(keys)) = (self.keyed, &self.keys)
            && opens_whole(&self.dir.join(&keyed), keys, self.sha256)
        {
            return Ok(keep(Some(placement_of(&self.dir, keyed)?), true));
        }
        Ok(Stored::Replace)
    }
}

fn keep(record: Option<Placement>, named_here: bool) -> Stored {
    Stored::Keep { record, named_here }
}

#[cfg(test)]
#[path = "stored_copy/tests.rs"]
mod tests;
