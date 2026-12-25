// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The media files after a change of the data key.
//!
//! The change itself is one rename of the database (`crate::db::key_change`). From then on the
//! database keeps the key before, sealed under the new one, until no file needs it any more. That
//! record is what makes a killed change finish: `change-data-key` run again, or the next start,
//! finds it here and goes on.

use std::path::PathBuf;

use anyhow::Context;

use crate::media::rekey::{Moved, Rekey};
use crate::media::sealed_blob::BlobKeys;
use crate::store::Store;

/// How often a long run says how far it is.
const SAY_EVERY: usize = 1000;

/// Seals every media file under `root` that still needs the key before with the store's own key,
/// then forgets the key before. Answers how many files neither key opens; those are left alone.
/// Nothing may serve or write media meanwhile.
pub async fn finish(store: &Store, root: impl Into<PathBuf>) -> anyhow::Result<usize> {
    let Some(before) = store.key_before().await? else {
        return Ok(0);
    };
    tracing::info!("the data key was changed; sealing the uploaded files under the new one");
    let rekey = Rekey::new(root, BlobKeys::derive(&before), store.blob_keys());
    let mut left = 0;

    let files = store.sealed_blobs().await?;
    let all = files.len();
    for (done, (sha256, suffix, stored)) in files.into_iter().enumerate() {
        if done > 0 && done % SAY_EVERY == 0 {
            tracing::info!(
                done,
                all,
                "sealing the uploaded files under the new data key"
            );
        }
        let Ok(sha) = <[u8; 32]>::try_from(sha256.as_slice()) else {
            continue;
        };
        let moved = rekey.content(sha, suffix.clone()).await;
        match moved.with_context(|| format!("sealing {stored} again"))? {
            Moved::To(placement) => {
                store.move_sealed_blob(&sha256, &suffix, &placement).await?;
                rekey.drop_old_content(sha, &suffix).await?;
            }
            Moved::Left => left += 1,
        }
    }
    for (name, stored) in store.sealed_picture_files().await? {
        let moved = rekey.picture(stored.clone()).await;
        match moved.with_context(|| format!("sealing {stored} again"))? {
            Moved::To(placement) => {
                let change = crate::media::LedgerChange::ProfilePlaced { name, placement };
                store.apply_ledger_change(change).await?;
            }
            Moved::Left => left += 1,
        }
    }
    left += rekey.unrecorded().await?;
    if left > 0 {
        tracing::warn!(
            left,
            "files that neither the old nor the new data key opens were left as they are"
        );
        store.reconcile_blob_ledger().await?;
    }
    store.forget_key_before().await?;
    tracing::info!("every uploaded file is under the new data key");
    Ok(left)
}
