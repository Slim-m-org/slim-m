// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Holding an attachment's row against its files before one of them goes. The database and the
//! files can come from different moments, after a backup was put back, and then the file the row
//! does not name is the only copy.

use crate::media::{Media, to_hex};
use crate::store::Store;
use crate::store::smaller::SmallerFile;

/// Whether the file that the row of `sha256` names is there and whole, so that the others may go.
/// Where only the other file is, the row is changed to name that one. The caller holds the blob
/// guard.
pub(crate) async fn agree(store: &Store, media: &Media, sha256: &[u8]) -> anyhow::Result<bool> {
    let Some(named) = store.named_file(sha256).await? else {
        return Ok(false);
    };
    let hex = to_hex(sha256);
    let there = media.stored_form(&hex, named.is_small).await?;
    let is_right = there.is_some_and(|there| {
        let digest = match named.is_small {
            true => named.small_sha256.as_deref(),
            false => Some(sha256),
        };
        there.size == named.size && digest == Some(&there.sha256[..])
    });
    if is_right {
        return Ok(true);
    }
    let Some(other) = media.stored_form(&hex, !named.is_small).await? else {
        return Ok(false);
    };
    let kind = other.content_type;
    match named.is_small {
        true if other.sha256 == sha256 => store.name_as_sent(sha256, other.size, kind).await?,
        false if other.has_end => {
            let small = SmallerFile {
                size: other.size,
                content_type: kind.unwrap_or_default(),
                sha256: other.sha256,
            };
            store.name_small(sha256, &small).await?;
        }
        _ => return Ok(false),
    }
    media.record_form(&hex, !named.is_small).await?;
    tracing::warn!(attachment = %hex, "an attachment's row named a file that is not there, and names the one that is now");
    Ok(true)
}

/// [`agree`] for a file that could not be opened as its row says.
pub(crate) async fn mend(store: &Store, media: &Media, sha256: &[u8]) {
    let _placing = media.blob_guard().await;
    if let Err(err) = agree(store, media, sha256).await {
        tracing::warn!(error = %err, attachment = %to_hex(sha256), "could not look for an attachment's other file");
    }
}
