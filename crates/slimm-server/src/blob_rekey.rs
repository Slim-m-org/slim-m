// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The media files after a change of the data key.
//!
//! The change itself is one rename of the database (`crate::db::key_change`). From then on the
//! database keeps the key before, sealed under the new one, until no file needs it any more. That
//! record is what makes a killed change finish: `change-data-key` run again, or the next start,
//! finds it here and goes on.

use std::path::PathBuf;

use anyhow::Context;
use futures_util::{StreamExt, TryStreamExt};

use crate::media::rekey::{Moved, Rekey};
use crate::media::sealed_blob::BlobKeys;
use crate::store::{PlacedBlob, Store};

/// How often a long run says how far it is.
const SAY_EVERY: usize = 1000;
/// Small files wait for the disk most of the time, so some are sealed at once and share a commit.
const AT_ONCE: usize = 8;
pub(crate) const GROUP: usize = 64;
/// About how much more room the files need meanwhile, unless one alone is larger.
pub(crate) const GROUP_BYTES: u64 = 64 * 1024 * 1024;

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
    let (mut group, mut bytes) = (Vec::new(), 0);
    for (done, (sha256, suffix, stored)) in files.into_iter().enumerate() {
        if done > 0 && done % SAY_EVERY == 0 {
            tracing::info!(
                done,
                all,
                "sealing the uploaded files under the new data key"
            );
        }
        let Ok(sha256) = <[u8; 32]>::try_from(sha256.as_slice()) else {
            continue;
        };
        bytes += rekey.len_of(&stored);
        group.push((sha256, suffix, stored));
        if group.len() >= GROUP || bytes >= GROUP_BYTES {
            left += move_group(store, &rekey, std::mem::take(&mut group)).await?;
            bytes = 0;
        }
    }
    left += move_group(store, &rekey, group).await?;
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

/// The old files of a group stay until the commit that names the new ones, so all of them are there
/// twice for a while. Answers how many no key opened.
async fn move_group(
    store: &Store,
    rekey: &Rekey,
    group: Vec<([u8; 32], String, String)>,
) -> anyhow::Result<usize> {
    let all = group.len();
    let resealed = futures_util::stream::iter(group).map(|(sha256, suffix, stored)| async move {
        let moved = rekey.content(sha256, suffix.clone()).await;
        let moved = moved.with_context(|| format!("sealing {stored} again"))?;
        anyhow::Ok(match moved {
            Moved::To(to) => Some(PlacedBlob { sha256, suffix, to }),
            Moved::Left => None,
        })
    });
    let resealed: Vec<Option<PlacedBlob>> =
        resealed.buffer_unordered(AT_ONCE).try_collect().await?;
    let moved: Vec<PlacedBlob> = resealed.into_iter().flatten().collect();
    store.move_sealed_blobs(&moved).await?;
    for blob in &moved {
        rekey.drop_old_content(blob.sha256, &blob.suffix).await?;
    }
    Ok(all - moved.len())
}
