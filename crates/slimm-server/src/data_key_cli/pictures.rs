// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Trying a key on the sealed profile pictures a database records. A sealed picture keeps its
//! fixed name, so unlike an attachment's keyed name its row cannot tell the key: only opening can.

use std::path::Path;

use sha2::{Digest, Sha256};
use sqlx::SqlitePool;

use super::verdict::Pictures;
use crate::data_key::DataKey;
use crate::media::sealed_blob::{self, BlobKeys};

/// Pictures opened at most: one that opens proves the key, and a large space has thousands.
const TRIED_AT_MOST: usize = 16;
/// Far past any picture the server accepts, so a stray large file is never read into memory.
const LARGEST_PICTURE: u64 = 64 << 20;

type Row = (String, i64, Vec<u8>);

/// The recorded sealed pictures, and how many of those under `media`/avatars that still hold
/// their recorded bytes `key` opens; with no `media` none is tried.
pub async fn try_key(
    pool: &SqlitePool,
    media: Option<&Path>,
    key: &DataKey,
) -> anyhow::Result<Pictures> {
    let rows = sealed_rows(pool).await?;
    let sealed = rows.len();
    let Some(avatars) = media.map(|media| media.join("avatars")) else {
        return Ok(Pictures {
            sealed,
            ..Pictures::default()
        });
    };
    let keys = BlobKeys::derive(key);
    let tried = tokio::task::spawn_blocking(move || {
        let mut pictures = Pictures {
            sealed,
            ..Pictures::default()
        };
        let recorded = rows.iter().filter_map(|row| recorded_bytes(&avatars, row));
        for bytes in recorded.take(TRIED_AT_MOST) {
            match sealed_blob::open(&keys, &bytes) {
                Ok(_) => pictures.opened += 1,
                Err(_) => pictures.failed += 1,
            }
        }
        pictures
    })
    .await?;
    Ok(tried)
}

async fn sealed_rows(pool: &SqlitePool) -> anyhow::Result<Vec<Row>> {
    let ledger: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'profile_files')",
    )
    .fetch_one(pool)
    .await?;
    if !ledger {
        return Ok(Vec::new());
    }
    Ok(sqlx::query_as(
        "SELECT stored_name, stored_size, stored_sha256 FROM profile_files
         WHERE stored_name LIKE '%.sealed' ORDER BY name",
    )
    .fetch_all(pool)
    .await?)
}

/// The file's bytes when it is the one the row recorded; a file replaced since, or a damaged
/// one, would say nothing about the key.
fn recorded_bytes(avatars: &Path, (stored_name, size, digest): &Row) -> Option<Vec<u8>> {
    if stored_name.contains('/') || stored_name.starts_with('.') {
        return None;
    }
    let path = avatars.join(stored_name);
    let len = std::fs::metadata(&path).ok()?.len();
    if len > LARGEST_PICTURE || i64::try_from(len).ok()? != *size {
        return None;
    }
    let bytes = std::fs::read(&path).ok()?;
    (Sha256::digest(&bytes).as_slice() == digest.as_slice()).then_some(bytes)
}
