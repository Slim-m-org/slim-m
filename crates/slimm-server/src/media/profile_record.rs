// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What each profile picture file holds, recorded in the ledger for the backup.
//!
//! A picture keeps a fixed name and is replaced in place, so only a recorded size and sha256
//! tell the backup a changed picture from a damaged one. Each write records the file once it is
//! in place, each delete drops the row, and `crate::profile_sweep` brings a row in line with its
//! file: a picture written before the ledger knew about pictures, or one a crash replaced before
//! its row moved. Only a file that proves whole is recorded, so a damaged one never becomes the
//! digest the backup trusts: a sealed copy must open end to end under the current keys, and a
//! plain copy proves nothing, so it is recorded only where there was no row to contradict.

use std::io;
use std::path::Path;
use std::sync::PoisonError;

use super::Media;
use super::blob_ledger::{LedgerChange, Placement};
use super::blob_store::{self, BlobName, SEALED_SUFFIX, Sealing};

/// What bringing one picture's row in line with its file did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PictureRecord {
    /// There is no file, or its row already describes it.
    Unchanged,
    /// The file had no row, or differed from its row, and proved whole, so it is recorded now.
    Recorded,
    /// The file cannot be proven whole, so its row stays as it was; carries the file name.
    Unproven(String),
}

impl Media {
    pub(super) async fn record_profile(&self, key: &str, placement: Placement) -> io::Result<()> {
        let name = key.to_owned();
        let stored_name = placement.stored_name.clone();
        self.ledger
            .record(LedgerChange::ProfilePlaced { name, placement })
            .await?;
        self.ledger.placed(&stored_name);
        Ok(())
    }

    pub(super) async fn forget_profile(&self, key: &str) -> io::Result<()> {
        let name = key.to_owned();
        self.ledger
            .record(LedgerChange::ProfileRemoved { name })
            .await
    }

    /// Records profile picture `key` as it lies on disk when `row`, its row read under
    /// [`Media::profile_guard`], is missing or differs and the file proves whole. Hold the guard
    /// across the call.
    pub async fn reconcile_profile_file(
        &self,
        key: &str,
        row: Option<Placement>,
    ) -> io::Result<PictureRecord> {
        if key.starts_with('.') || key.contains('/') || key.ends_with(SEALED_SUFFIX) {
            return Ok(PictureRecord::Unchanged);
        }
        let (dir, name, sealing) = self.profile_blob(key);
        let found =
            blob_store::blocking(move || examine(&dir, name.borrow(), &sealing, row)).await?;
        match found {
            Examined::Nothing => Ok(PictureRecord::Unchanged),
            Examined::Unproven(file) => Ok(PictureRecord::Unproven(file)),
            Examined::Whole(placement) => {
                self.record_profile(key, placement).await?;
                Ok(PictureRecord::Recorded)
            }
        }
    }

    /// The picture files the last reconcile could not prove whole, for the admin alert.
    pub fn unproven_profile_files(&self) -> Vec<String> {
        self.unproven_pictures
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    /// Replaces the list [`Media::unproven_profile_files`] reads; whether it changed.
    pub fn set_unproven_profile_files(&self, files: Vec<String>) -> bool {
        let mut held = self
            .unproven_pictures
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        let changed = *held != files;
        *held = files;
        changed
    }
}

enum Examined {
    Nothing,
    Whole(Placement),
    Unproven(String),
}

/// How a fixed-name blob lies against its row: its sealed copy when one is there, else its plain
/// copy, and whether a file the row does not describe proves whole enough to record.
fn examine(
    dir: &Path,
    name: BlobName<'_>,
    sealing: &Sealing,
    row: Option<Placement>,
) -> io::Result<Examined> {
    let sealed = sealing
        .keys()
        .and_then(|keys| name.keyed(keys).map(|keyed| (keyed, keys)))
        .filter(|(keyed, _)| dir.join(keyed).is_file());
    let (file, keys) = match sealed {
        Some((keyed, keys)) => (keyed, Some(keys)),
        None if dir.join(name.plain()).is_file() => (name.plain(), None),
        None => return Ok(Examined::Nothing),
    };
    let placement = blob_store::placement_of(dir, file.clone())?;
    if row.as_ref() == Some(&placement) {
        return Ok(Examined::Nothing);
    }
    let whole = match keys {
        Some(keys) => blob_store::opens_whole(&dir.join(&file), keys, None),
        None => row.is_none(),
    };
    Ok(if whole {
        Examined::Whole(placement)
    } else {
        Examined::Unproven(file)
    })
}
