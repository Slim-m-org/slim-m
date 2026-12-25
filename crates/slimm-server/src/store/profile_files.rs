// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The record of what each profile picture file holds; see `crate::media::blob_ledger`.

use std::collections::HashSet;

use super::Store;
use crate::media::{LedgerChange, Placement};

impl Store {
    pub(super) async fn apply_profile_change(&self, change: LedgerChange) -> anyhow::Result<()> {
        match change {
            LedgerChange::ProfilePlaced { name, placement } => {
                sqlx::query(
                    "INSERT INTO profile_files (name, stored_name, stored_size, stored_sha256)
                     VALUES (?, ?, ?, ?)
                     ON CONFLICT (name) DO UPDATE SET
                         stored_name = excluded.stored_name,
                         stored_size = excluded.stored_size,
                         stored_sha256 = excluded.stored_sha256",
                )
                .bind(name)
                .bind(placement.stored_name)
                .bind(i64::try_from(placement.stored_size)?)
                .bind(placement.stored_sha256.to_vec())
                .execute(&self.writer)
                .await?;
            }
            LedgerChange::ProfileRemoved { name } => {
                sqlx::query("DELETE FROM profile_files WHERE name = ?")
                    .bind(name)
                    .execute(&self.writer)
                    .await?;
            }
            other => anyhow::bail!("not a profile picture change: {other:?}"),
        }
        Ok(())
    }

    /// Where profile picture `name` is recorded as stored, if it is.
    pub async fn profile_file_row(&self, name: &str) -> anyhow::Result<Option<Placement>> {
        let row: Option<(String, i64, Vec<u8>)> = sqlx::query_as(
            "SELECT stored_name, stored_size, stored_sha256 FROM profile_files WHERE name = ?",
        )
        .bind(name)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|(stored_name, stored_size, digest)| Placement {
            stored_name,
            stored_size: u64::try_from(stored_size).unwrap_or(u64::MAX),
            stored_sha256: digest.try_into().unwrap_or([0; 32]),
        }))
    }

    /// The name of every profile picture with a row.
    pub async fn recorded_profile_files(&self) -> anyhow::Result<HashSet<String>> {
        let names: Vec<String> = sqlx::query_scalar("SELECT name FROM profile_files")
            .fetch_all(&self.pool)
            .await?;
        Ok(names.into_iter().collect())
    }
}
