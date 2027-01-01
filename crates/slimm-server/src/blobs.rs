// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Releasing attachment bytes safely, and reclaiming any that leaked.
//!
//! Bytes are content-addressed and shared, so a release is "remove the rows,
//! then unlink the file if nothing points at it". Done naively, an identical
//! upload landing between those two steps kept the old file, inserted a fresh
//! row, and then lost the file (issue 2077). Both sides now hold
//! [`Media::blob_guard`]: an upload across placing its bytes and inserting its
//! row, a release across checking for a row and unlinking.
//!
//! The scan covers what a release cannot: a delete that failed after its rows
//! were gone, a temp file a crash or cancelled request left behind (issues
//! 2069, 2071, 2076). It never removes a copy the seal sweep set aside as
//! damaged; see `media::set_aside`.

use std::collections::HashSet;
use std::time::{Duration, SystemTime};

use crate::media::originals::{ORIGINAL_SUFFIX, SMALL_SUFFIX};
use crate::media::{self, Media};
use crate::store::Store;

/// A temp file older than this belongs to no request still running.
const TEMP_FILE_GRACE: Duration = Duration::from_secs(60 * 60);
/// Bytes written before their row exist briefly by design; older ones with
/// no row are leaks.
const ORPHAN_FILE_GRACE: Duration = Duration::from_secs(24 * 60 * 60);

/// Unlinks `hex`'s bytes unless a row still points at them. A failure keeps
/// the file, which the scan retries later.
pub async fn release(store: &Store, media: &Media, hex: &str) {
    let Some(sha256) = media::from_hex(hex) else {
        return;
    };
    let _guard = media.blob_guard().await;
    match store.attachment_summary(&sha256).await {
        Ok(None) => {}
        Ok(Some(_)) => return,
        Err(err) => {
            tracing::warn!(error = %err, attachment = %hex, "could not check an attachment before deleting its file");
            return;
        }
    }
    if let Err(err) = media.delete_attachment(hex).await {
        tracing::warn!(error = %err, attachment = %hex, "failed to delete a released attachment file");
    }
}

/// Removes stale temp files and old bytes no row points at; returns how many
/// files went.
pub async fn collect_garbage(
    store: &Store,
    media: &Media,
    now: SystemTime,
) -> anyhow::Result<usize> {
    let sealed = live_sealed_names(store, media).await?;
    let mut removed = collect_stale_previews(store, media, &sealed, now).await?;
    removed += crate::profile_sweep::collect_profile_files(store, media, now).await?;
    for (name, modified) in media.attachment_files().await? {
        let age = now.duration_since(modified).unwrap_or_default();
        if name.starts_with(".tmp-") {
            if age >= TEMP_FILE_GRACE && media.remove_temp_file(&name).await.is_ok() {
                removed += 1;
            }
            continue;
        }
        // A copy the seal sweep set aside is the operator's to inspect and remove.
        if name.ends_with(media::DAMAGED_SUFFIX) {
            continue;
        }
        let (base, _) = parts(&name);
        if age < ORPHAN_FILE_GRACE || !is_content_name(base) {
            continue;
        }
        let leftover_of = replaced(store, &name).await?;
        if sealed.contains(base) && leftover_of.is_none() {
            continue;
        }
        let _guard = media.blob_guard().await;
        if is_live(store, media, base).await? || store.sealed_blob_is_live(&name).await? {
            let Some(sha256) = leftover_of else {
                continue;
            };
            // The row can be from another moment than the files; then this is the only copy.
            let is_whole = crate::smaller::agree(store, media, &sha256).await?;
            if !is_whole || replaced(store, &name).await?.is_none() {
                continue;
            }
        }
        media.remove_attachment_file(&name).await?;
        removed += 1;
    }
    Ok(removed)
}

/// A content file's name without its suffix, and the suffix.
fn parts(name: &str) -> (&str, &str) {
    [ORIGINAL_SUFFIX, SMALL_SUFFIX]
        .into_iter()
        .find_map(|suffix| Some((name.strip_suffix(suffix)?, suffix)))
        .unwrap_or((name, ""))
}

/// The attachment `name` belongs to, where that is stored as other files than this one: what a
/// smaller file took the place of, or a smaller file whose row never came.
async fn replaced(store: &Store, name: &str) -> anyhow::Result<Option<Vec<u8>>> {
    let (base, suffix) = parts(name);
    let recorded = store.content_of_sealed_file(name).await?;
    let plain = || Some((media::from_hex(base)?, suffix.to_owned()));
    let Some((sha256, suffix)) = recorded.or_else(plain) else {
        return Ok(None);
    };
    let Some((small, original)) = store.stored_forms(&sha256).await? else {
        return Ok(None);
    };
    let is_replaced = match suffix.as_str() {
        ORIGINAL_SUFFIX => !original,
        SMALL_SUFFIX => !small,
        _ => small,
    };
    Ok(is_replaced.then_some(sha256))
}

/// [`has_row`], run under the blob guard, so the sealed names are recomputed too: an identical
/// upload may have revived one since the scan started, keeping the old file and its old write time.
async fn is_live(store: &Store, media: &Media, name: &str) -> anyhow::Result<bool> {
    Ok(has_row(store, name).await? || live_sealed_names(store, media).await?.contains(name))
}

/// Whether `name`, a plain or sealed content name, belongs to an attachment row. The ledger
/// decides for a sealed one, set-aside rows included, so a data key that changed cannot make the
/// files another key sealed look orphaned.
async fn has_row(store: &Store, name: &str) -> anyhow::Result<bool> {
    let Some(sha256) = media::from_hex(name) else {
        return Ok(true);
    };
    Ok(
        store.sealed_blob_is_live(name).await?
            || store.attachment_summary(&sha256).await?.is_some(),
    )
}

/// The sealed file name of every attachment a row names; empty when the store has no blob keys.
async fn live_sealed_names(store: &Store, media: &Media) -> anyhow::Result<HashSet<String>> {
    if !media.sealing().has_keys() {
        return Ok(HashSet::new());
    }
    Ok(store
        .attachment_shas()
        .await?
        .iter()
        .filter_map(|sha256| media.sealed_name(&media::to_hex(sha256)))
        .collect())
}

/// Removes previews whose attachment is gone; `delete_attachment` covers the normal path. A
/// sealed preview is named like its attachment's sealed file, so the ledger answers for it too.
async fn collect_stale_previews(
    store: &Store,
    media: &Media,
    sealed: &HashSet<String>,
    now: SystemTime,
) -> anyhow::Result<usize> {
    let mut removed = 0;
    for (name, modified) in media.previews().files().await? {
        let age = now.duration_since(modified).unwrap_or_default();
        let stale_temp = name.starts_with(".tmp-") && age >= TEMP_FILE_GRACE;
        let base = name.split('.').next().unwrap_or_default();
        let orphan = age >= ORPHAN_FILE_GRACE
            && is_content_name(base)
            && !sealed.contains(base)
            && !has_row(store, base).await?;
        if (stale_temp || orphan) && media.previews().remove_file(&name).await.is_ok() {
            removed += 1;
        }
    }
    Ok(removed)
}

/// A sha256 in lowercase hex: the only names content files have.
fn is_content_name(name: &str) -> bool {
    name.len() == 64
        && name
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_lowercase_sha256_names_count_as_content() {
        assert!(is_content_name(&"a".repeat(64)));
        assert!(!is_content_name(&"A".repeat(64)));
        assert!(!is_content_name(&"a".repeat(63)));
        assert!(!is_content_name(".tmp-0190"));
        assert!(!is_content_name("space-banner"));
    }
}
