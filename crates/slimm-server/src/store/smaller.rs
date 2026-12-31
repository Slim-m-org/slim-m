// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which stored files a smaller one took the place of (decision 0180).

use super::Store;

mod copied;
mod forms;
mod pass;
mod tries;
pub use pass::{Amount, PassRow, PassState, Scope};
pub(crate) use pass::{Outcome, WaitingFile};

/// The step that looks at pictures; `attachments.looked_at` keeps the newest that saw a file.
pub(crate) const PICTURE_STEP: i64 = 1;
/// The one that looks at videos. As kinds of files the two are bits, so 3 is both.
pub(crate) const VIDEO_STEP: i64 = 2;
/// A video that failed so often waits for the next check.
pub(crate) const SKIPPED_AT: i64 = 2;

/// A smaller file as its attachment's row describes it.
#[derive(Debug, Clone)]
pub(crate) struct SmallerFile {
    pub(crate) size: i64,
    pub(crate) content_type: &'static str,
    pub(crate) sha256: Vec<u8>,
}

impl Store {
    /// Whether a smaller file is what attachment `sha256` is stored as.
    pub async fn is_stored_small(&self, sha256: &[u8]) -> anyhow::Result<bool> {
        let full: Option<i64> =
            sqlx::query_scalar("SELECT full_size FROM attachments WHERE sha256 = ?")
                .bind(sha256)
                .fetch_optional(&self.pool)
                .await?;
        Ok(full.is_some_and(|full| full > 0))
    }

    /// The size and type of the smaller file that attachment `sha256` is stored as, if it is.
    pub(crate) async fn smaller_file(
        &self,
        sha256: &[u8],
    ) -> anyhow::Result<Option<(i64, String)>> {
        Ok(sqlx::query_as(
            "SELECT size, content_type FROM attachments WHERE sha256 = ? AND full_size > 0",
        )
        .bind(sha256)
        .fetch_optional(&self.pool)
        .await?)
    }

    /// Notes that `step` is done with a file, whether or not it changed.
    pub(crate) async fn note_looked_at(&self, sha256: &[u8], step: i64) -> anyhow::Result<()> {
        sqlx::query("UPDATE attachments SET looked_at = MAX(looked_at, ?) WHERE sha256 = ?")
            .bind(step)
            .bind(sha256)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// The files of `sha256` that its row names, as `(smaller, kept original)`; `None` without a row.
    pub(crate) async fn stored_forms(&self, sha256: &[u8]) -> anyhow::Result<Option<(bool, bool)>> {
        Ok(sqlx::query_as(
            "SELECT full_size > 0, original_size > 0 FROM attachments WHERE sha256 = ?",
        )
        .bind(sha256)
        .fetch_optional(&self.pool)
        .await?)
    }
}

type Tx<'a> = sqlx::Transaction<'a, sqlx::Sqlite>;

/// Only a file that is still as it was sent, so its full size is never taken from a smaller one.
pub(super) async fn set_smaller(
    tx: &mut Tx<'_>,
    sha256: &[u8],
    small: &SmallerFile,
) -> Result<bool, sqlx::Error> {
    let done = sqlx::query(
        "UPDATE attachments SET full_size = size, size = ?, content_type = ?, small_sha256 = ?,
                                looked_at = MAX(looked_at, ?)
         WHERE sha256 = ? AND full_size = 0",
    )
    .bind(small.size)
    .bind(small.content_type)
    .bind(&small.sha256)
    .bind(PICTURE_STEP)
    .bind(sha256)
    .execute(&mut **tx)
    .await?;
    Ok(done.rows_affected() == 1)
}

/// For a file whose row was just made: a step looked at it. `small`: what was sent weighed so much,
/// and the digest of the smaller file stored for it.
pub(super) async fn note_new_file(
    tx: &mut Tx<'_>,
    sha256: &[u8],
    small: Option<(i64, &[u8])>,
) -> Result<(), sqlx::Error> {
    let (full_size, digest) = small.unzip();
    let sql =
        "UPDATE attachments SET full_size = ?, small_sha256 = ?, looked_at = ? WHERE sha256 = ?";
    sqlx::query(sql)
        .bind(full_size.unwrap_or(0))
        .bind(digest)
        .bind(PICTURE_STEP)
        .bind(sha256)
        .execute(&mut **tx)
        .await?;
    Ok(())
}

async fn forget_original(tx: &mut Tx<'_>, sha256: &[u8]) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE attachments SET original_size = 0, original_content_type = '',
                                original_filename = '', original_uploaded_by = NULL
         WHERE sha256 = ?",
    )
    .bind(sha256)
    .execute(&mut **tx)
    .await?;
    Ok(())
}
