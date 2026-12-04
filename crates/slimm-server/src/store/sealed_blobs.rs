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

    /// Every sealed blob as (sha256, suffix, stored name), for tests and the sweep.
    pub async fn sealed_blobs(&self) -> anyhow::Result<Vec<(Vec<u8>, String, String)>> {
        Ok(sqlx::query_as(
            "SELECT sha256, suffix, stored_name FROM sealed_blobs ORDER BY stored_name",
        )
        .fetch_all(&self.pool)
        .await?)
    }
}
