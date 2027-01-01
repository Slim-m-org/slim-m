// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The record of where each sealed content blob lives; see `crate::media::blob_ledger`.

use super::Store;
use crate::media::{BlobLedger, LedgerChange, Placement};

/// A content blob and the file that holds it from now on.
pub(crate) struct PlacedBlob {
    pub(crate) sha256: [u8; 32],
    pub(crate) suffix: String,
    pub(crate) to: Placement,
}

const PLACE: &str = "INSERT INTO sealed_blobs
         (sha256, suffix, stored_name, stored_size, stored_sha256)
     VALUES (?, ?, ?, ?, ?)
     ON CONFLICT (sha256, suffix) DO UPDATE SET
         stored_size = excluded.stored_size,
         stored_sha256 = excluded.stored_sha256
     WHERE sealed_blobs.stored_name = excluded.stored_name";

impl Store {
    /// The ledger a [`crate::media::Media`] records its sealed blobs in.
    pub fn blob_ledger(&self) -> BlobLedger {
        let (recorder, reader, asker) = (self.clone(), self.clone(), self.clone());
        BlobLedger::new(
            move |change| {
                let store = recorder.clone();
                Box::pin(async move { store.apply_ledger_change(change).await })
            },
            move |sha256, suffix| {
                let store = reader.clone();
                Box::pin(async move { store.sealed_blob_row(&sha256, &suffix).await })
            },
        )
        .with_stored_small(move |sha256| {
            let store = asker.clone();
            Box::pin(async move { store.is_stored_small(&sha256).await })
        })
    }

    /// Where content `sha256` with `suffix` is recorded as stored sealed. A digest of the wrong
    /// length reads as all zeros, which no file matches, so the next write re-derives the row.
    pub async fn sealed_blob_row(
        &self,
        sha256: &[u8],
        suffix: &str,
    ) -> anyhow::Result<Option<Placement>> {
        let row: Option<(String, i64, Vec<u8>)> = sqlx::query_as(
            "SELECT stored_name, stored_size, stored_sha256 FROM sealed_blobs
             WHERE sha256 = ? AND suffix = ?",
        )
        .bind(sha256)
        .bind(suffix)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|(stored_name, stored_size, digest)| Placement {
            stored_name,
            stored_size: u64::try_from(stored_size).unwrap_or(u64::MAX),
            stored_sha256: digest.try_into().unwrap_or([0; 32]),
        }))
    }

    pub async fn apply_ledger_change(&self, change: LedgerChange) -> anyhow::Result<()> {
        match change {
            LedgerChange::Placed {
                sha256,
                suffix,
                placement,
            } => {
                let applied = sqlx::query(PLACE)
                    .bind(sha256)
                    .bind(suffix)
                    .bind(placement.stored_name)
                    .bind(i64::try_from(placement.stored_size)?)
                    .bind(placement.stored_sha256.to_vec())
                    .execute(&self.writer)
                    .await?
                    .rows_affected();
                anyhow::ensure!(
                    applied == 1,
                    "a sealed_blobs row already names another file for this content"
                );
            }
            LedgerChange::Removed { sha256, suffix } => {
                sqlx::query("DELETE FROM sealed_blobs WHERE sha256 = ? AND suffix = ?")
                    .bind(sha256)
                    .bind(suffix)
                    .execute(&self.writer)
                    .await?;
            }
            LedgerChange::RemovedStored { stored_name } => {
                sqlx::query("DELETE FROM sealed_blobs WHERE stored_name = ?")
                    .bind(stored_name)
                    .execute(&self.writer)
                    .await?;
            }
            change @ (LedgerChange::ProfilePlaced { .. } | LedgerChange::ProfileRemoved { .. }) => {
                self.apply_profile_change(change).await?;
            }
        }
        Ok(())
    }

    /// Records blobs that are sealed now, all in one commit; each file is in its place before.
    pub(crate) async fn place_sealed_blobs(&self, placed: &[PlacedBlob]) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        for blob in placed {
            let applied = sqlx::query(PLACE)
                .bind(&blob.sha256[..])
                .bind(&blob.suffix)
                .bind(&blob.to.stored_name)
                .bind(i64::try_from(blob.to.stored_size)?)
                .bind(blob.to.stored_sha256.to_vec())
                .execute(&mut *tx)
                .await?
                .rows_affected();
            anyhow::ensure!(
                applied == 1,
                "a sealed_blobs row already names another file for this content"
            );
        }
        tx.commit().await?;
        Ok(())
    }

    /// Points each row at the file its content has now, all in one commit. Only for a change of the
    /// data key, where the copy under the new name is whole before.
    pub(crate) async fn move_sealed_blobs(&self, moved: &[PlacedBlob]) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        for blob in moved {
            sqlx::query(
                "UPDATE sealed_blobs SET stored_name = ?, stored_size = ?, stored_sha256 = ?
                 WHERE sha256 = ? AND suffix = ?",
            )
            .bind(&blob.to.stored_name)
            .bind(i64::try_from(blob.to.stored_size)?)
            .bind(blob.to.stored_sha256.to_vec())
            .bind(&blob.sha256[..])
            .bind(&blob.suffix)
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await?;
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
                                    WHERE s.sha256 = a.sha256 AND s.suffix =
                                          CASE WHEN a.full_size > 0 THEN '.small' ELSE '' END) AS attachment,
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

    /// Whether `stored_name` is a sealed blob of an attachment that still has a row, including one
    /// set aside because the running key did not seal it.
    pub async fn sealed_blob_is_live(&self, stored_name: &str) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM (SELECT sha256 FROM sealed_blobs WHERE stored_name = ?
                                           UNION ALL
                                           SELECT sha256 FROM lost_sealed_blobs WHERE stored_name = ?) s
                            JOIN attachments a ON a.sha256 = s.sha256)",
        )
        .bind(stored_name)
        .bind(stored_name)
        .fetch_one(&self.pool)
        .await?)
    }

    /// The content and suffix sealed as `stored_name`, by the running data key.
    pub(crate) async fn content_of_sealed_file(
        &self,
        stored_name: &str,
    ) -> anyhow::Result<Option<(Vec<u8>, String)>> {
        Ok(
            sqlx::query_as("SELECT sha256, suffix FROM sealed_blobs WHERE stored_name = ?")
                .bind(stored_name)
                .fetch_optional(&self.pool)
                .await?,
        )
    }

    /// Whether a sealed copy of content `sha256` with `suffix` is recorded.
    pub async fn has_sealed_blob(&self, sha256: &[u8], suffix: &str) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM sealed_blobs WHERE sha256 = ? AND suffix = ?)",
        )
        .bind(sha256)
        .bind(suffix)
        .fetch_one(&self.pool)
        .await?)
    }

    pub(crate) async fn has_sealed_blobs(&self) -> anyhow::Result<bool> {
        Ok(
            sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM sealed_blobs)")
                .fetch_one(&self.pool)
                .await?,
        )
    }

    /// Plaintext bytes of the attachments and kept originals with no sealed copy recorded yet.
    pub async fn unsealed_media_bytes(&self) -> anyhow::Result<u64> {
        let total: i64 = sqlx::query_scalar(
            "SELECT COALESCE(SUM(
                 CASE WHEN EXISTS (SELECT 1 FROM sealed_blobs s
                                   WHERE s.sha256 = a.sha256 AND s.suffix =
                                         CASE WHEN a.full_size > 0 THEN '.small' ELSE '' END)
                      THEN 0 ELSE a.size END
                 + CASE WHEN a.original_size > 0 AND NOT EXISTS (SELECT 1 FROM sealed_blobs s
                                   WHERE s.sha256 = a.sha256 AND s.suffix = '.orig')
                      THEN a.original_size ELSE 0 END), 0)
             FROM attachments a",
        )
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
