// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What each profile picture file holds, recorded in the ledger for the backup.
//!
//! A picture keeps a fixed name and is replaced in place, so only a recorded size and sha256
//! tell the backup a changed picture from a damaged one. Each write records the file once it is
//! in place, each delete drops the row, and `crate::profile_sweep` records a picture written
//! before the ledger knew about pictures.

use std::io;
use std::path::Path;

use super::Media;
use super::blob_ledger::{LedgerChange, Placement};
use super::blob_store::{self, BlobName, SEALED_SUFFIX, Sealing};

impl Media {
    pub(super) async fn record_profile(&self, key: &str, placement: Placement) -> io::Result<()> {
        let name = key.to_owned();
        self.ledger
            .record(LedgerChange::ProfilePlaced { name, placement })
            .await
    }

    pub(super) async fn forget_profile(&self, key: &str) -> io::Result<()> {
        let name = key.to_owned();
        self.ledger
            .record(LedgerChange::ProfileRemoved { name })
            .await
    }

    /// Records profile picture `key` as it lies on disk; whether there was a file to record. A
    /// sealed copy must open whole under the current keys, so a damaged file never becomes the
    /// digest the backup trusts. Hold [`Media::profile_guard`] across the call.
    pub async fn record_existing_profile_file(&self, key: &str) -> io::Result<bool> {
        if key.starts_with('.') || key.contains('/') || key.ends_with(SEALED_SUFFIX) {
            return Ok(false);
        }
        let (dir, name, sealing) = self.profile_blob(key);
        let placed =
            blob_store::blocking(move || existing_placement(&dir, name.borrow(), &sealing)).await?;
        let Some(placement) = placed else {
            return Ok(false);
        };
        self.record_profile(key, placement).await?;
        Ok(true)
    }
}

/// Where a fixed-name blob already lies: its sealed copy when one is there and opens whole under
/// the keys, else its plain copy. `None` when neither is there, or the sealed copy does not open.
fn existing_placement(
    dir: &Path,
    name: BlobName<'_>,
    sealing: &Sealing,
) -> io::Result<Option<Placement>> {
    if let Some(keys) = sealing.keys()
        && let Some(keyed) = name.keyed(keys)
        && dir.join(&keyed).is_file()
    {
        if !blob_store::opens_whole(&dir.join(&keyed), keys, None) {
            return Ok(None);
        }
        return blob_store::placement_of(dir, keyed).map(Some);
    }
    let plain = name.plain();
    if !dir.join(&plain).is_file() {
        return Ok(None);
    }
    blob_store::placement_of(dir, plain).map(Some)
}
