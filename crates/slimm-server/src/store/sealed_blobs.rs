// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The record of where each sealed content blob lives; see `crate::media::blob_ledger`.

use super::Store;
use crate::media::LedgerChange;

impl Store {
    pub async fn apply_ledger_change(&self, change: LedgerChange) -> anyhow::Result<()> {
        match change {
            LedgerChange::Placed {
                sha256,
                suffix,
                placement,
            } => {
                sqlx::query(
                    "INSERT INTO sealed_blobs
                         (sha256, suffix, stored_name, stored_size, stored_sha256)
                     VALUES (?, ?, ?, ?, ?)
                     ON CONFLICT (sha256, suffix) DO UPDATE SET
                         stored_name = excluded.stored_name,
                         stored_size = excluded.stored_size,
                         stored_sha256 = excluded.stored_sha256",
                )
                .bind(sha256)
                .bind(suffix)
                .bind(placement.stored_name)
                .bind(i64::try_from(placement.stored_size)?)
                .bind(placement.stored_sha256.to_vec())
                .execute(&self.pool)
                .await?;
            }
            LedgerChange::Removed { sha256, suffix } => {
                sqlx::query("DELETE FROM sealed_blobs WHERE sha256 = ? AND suffix = ?")
                    .bind(sha256)
                    .bind(suffix)
                    .execute(&self.pool)
                    .await?;
            }
            LedgerChange::RemovedStored { stored_name } => {
                sqlx::query("DELETE FROM sealed_blobs WHERE stored_name = ?")
                    .bind(stored_name)
                    .execute(&self.pool)
                    .await?;
            }
        }
        Ok(())
    }

    /// Attachments with a content blob not yet sealed, newest first, as (sha256, whether the
    /// attachment itself is unsealed, whether a kept original is).
    pub async fn unsealed_attachments(
        &self,
        limit: i64,
    ) -> anyhow::Result<Vec<(Vec<u8>, bool, bool)>> {
        let rows: Vec<(Vec<u8>, bool, bool)> = sqlx::query_as(
            "SELECT sha256, attachment, original FROM (
                 SELECT a.sha256, a.created_at,
                        NOT EXISTS (SELECT 1 FROM sealed_blobs s
                                    WHERE s.sha256 = a.sha256 AND s.suffix = '') AS attachment,
                        a.original_size > 0 AND NOT EXISTS (SELECT 1 FROM sealed_blobs s
                                    WHERE s.sha256 = a.sha256 AND s.suffix = '.orig') AS original
                 FROM attachments a
             )
             WHERE attachment OR original
             ORDER BY created_at DESC, sha256 DESC
             LIMIT ?",
        )
        .bind(limit)
        .fetch_all(&self.pool)
        .await?;
        Ok(rows)
    }

    /// Plaintext bytes of every stored attachment and kept original.
    pub async fn stored_media_bytes(&self) -> anyhow::Result<u64> {
        let total: i64 =
            sqlx::query_scalar("SELECT COALESCE(SUM(size + original_size), 0) FROM attachments")
                .fetch_one(&self.pool)
                .await?;
        Ok(u64::try_from(total).unwrap_or(0))
    }

    /// Every sealed blob as (sha256, suffix, stored name), for tests and the sweep.
    pub async fn sealed_blobs(&self) -> anyhow::Result<Vec<(Vec<u8>, String, String)>> {
        Ok(sqlx::query_as(
            "SELECT sha256, suffix, stored_name FROM sealed_blobs ORDER BY stored_name",
        )
        .fetch_all(&self.pool)
        .await?)
    }
}
