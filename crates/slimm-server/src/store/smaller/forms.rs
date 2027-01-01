// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What an attachment's row says of the file it is stored as, and setting that right.

use super::{SmallerFile, set_smaller};
use crate::store::Store;

/// The file a row names.
#[derive(Debug, Clone, PartialEq, Eq, sqlx::FromRow)]
pub(crate) struct NamedFile {
    pub(crate) size: i64,
    pub(crate) is_small: bool,
    pub(crate) small_sha256: Option<Vec<u8>>,
}

impl Store {
    pub(crate) async fn named_file(&self, sha256: &[u8]) -> anyhow::Result<Option<NamedFile>> {
        Ok(sqlx::query_as(
            "SELECT size, full_size > 0 AS is_small, small_sha256 FROM attachments WHERE sha256 = ?",
        )
        .bind(sha256)
        .fetch_optional(&self.pool)
        .await?)
    }

    /// The smaller file is there, and what was sent is not.
    pub(crate) async fn name_small(
        &self,
        sha256: &[u8],
        small: &SmallerFile,
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        set_smaller(&mut tx, sha256, small).await?;
        Ok(tx.commit().await?)
    }

    /// What was sent is there, and the smaller file is not. A later pass may look at it again.
    pub(crate) async fn name_as_sent(
        &self,
        sha256: &[u8],
        size: i64,
        content_type: Option<&str>,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE attachments SET size = ?, content_type = COALESCE(?, content_type),
                                    full_size = 0, small_sha256 = NULL, looked_at = 0
              WHERE sha256 = ?",
        )
        .bind(size)
        .bind(content_type)
        .bind(sha256)
        .execute(&self.writer)
        .await?;
        Ok(())
    }
}
