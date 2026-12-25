// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Trying a key on the sealed profile pictures a database records. A sealed picture keeps its
//! fixed name, so unlike an attachment's keyed name its row cannot tell the key: only opening can.
//! The server's start gate and `check-data-key` both judge a key by it.

use std::path::Path;

use sha2::{Digest, Sha256};
use sqlx::SqlitePool;

use super::Store;
use crate::data_key::DataKey;
use crate::data_key::source::Probe;
use crate::media::sealed_blob::{self, BlobKeys};

/// Pictures opened at most: one that opens proves the key, and a large space has thousands.
const TRIED_AT_MOST: usize = 16;
/// Far past any picture the server accepts, so a stray large file is never read into memory.
const LARGEST_PICTURE: u64 = 64 << 20;

/// The sealed profile pictures a database records, and how many of them a key was tried on.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct Pictures {
    pub sealed: usize,
    pub opened: usize,
    pub failed: usize,
}

type Row = (String, i64, Vec<u8>);

/// The recorded sealed pictures, and how many of those under `avatars` that still hold their
/// recorded bytes `key` opens; with no `avatars` none is tried.
pub async fn try_key(
    pool: &SqlitePool,
    avatars: Option<&Path>,
    key: &DataKey,
) -> anyhow::Result<Pictures> {
    let rows = sealed_rows(pool).await?;
    let sealed = rows.len();
    let Some(avatars) = avatars.map(Path::to_path_buf) else {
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

pub(super) async fn sealed_rows(pool: &SqlitePool) -> anyhow::Result<Vec<Row>> {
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

impl Store {
    /// The same store reading the sealed profile pictures under `avatars`.
    pub fn with_avatars_dir(mut self, avatars: std::path::PathBuf) -> Self {
        self.avatars_dir = Some(std::sync::Arc::new(avatars));
        self
    }

    /// Whether any profile picture is recorded as sealed, so a missing data key would lock it.
    pub async fn has_sealed_pictures(&self) -> anyhow::Result<bool> {
        Ok(!sealed_rows(&self.pool).await?.is_empty())
    }

    /// Each sealed profile picture as (its name, the file it is stored as).
    pub(crate) async fn sealed_picture_files(&self) -> anyhow::Result<Vec<(String, String)>> {
        Ok(sqlx::query_as(
            "SELECT name, stored_name FROM profile_files WHERE stored_name LIKE '%.sealed'",
        )
        .fetch_all(&self.pool)
        .await?)
    }

    /// What `key` makes of the sealed profile pictures: they prove or disprove it only when
    /// `others` (what it makes of every other sealed row) does not already prove it.
    pub(super) async fn probe_sealed_pictures(
        &self,
        key: &DataKey,
        others: Probe,
    ) -> anyhow::Result<Probe> {
        let pictures = try_key(
            &self.pool,
            self.avatars_dir.as_deref().map(std::path::PathBuf::as_path),
            key,
        )
        .await?;
        Ok(match (pictures.opened, pictures.failed) {
            (opened, _) if opened > 0 => Probe::Opens,
            (_, failed) if failed > 0 && others != Probe::Opens => Probe::Fails,
            _ => Probe::NoRows,
        })
    }
}
