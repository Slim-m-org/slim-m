// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The sealed list of Spaces a person asked the official one to remember (decision 0174).
//! The bytes are opaque here, and every query is keyed on their owner.

use super::{Store, now_ms};
use crate::ids::UserId;

/// The largest sealed list kept, the bound of the table's own check.
pub const MAX_SPACE_LIST_BYTES: usize = 32 * 1024;

pub struct SealedSpaceList {
    pub sealed: Vec<u8>,
    /// SHA-256 of what a device holding the key shows to read the list back.
    pub proof_hash: Vec<u8>,
    pub revision: i64,
}

/// A list as an app sends it.
pub struct NewSpaceList<'a> {
    pub sealed: &'a [u8],
    pub proof_hash: &'a [u8],
}

impl Store {
    pub async fn space_list(&self, user_id: UserId) -> anyhow::Result<Option<SealedSpaceList>> {
        let row = sqlx::query!(
            r#"SELECT sealed AS "sealed!", proof_hash AS "proof_hash!", revision AS "revision!"
               FROM space_lists WHERE user_id = ?"#,
            user_id
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|r| SealedSpaceList {
            sealed: r.sealed,
            proof_hash: r.proof_hash,
            revision: r.revision,
        }))
    }

    /// Writes over revision `replaces`, or starts a list where there is none.
    /// `None` when another device was faster, or the account is gone.
    ///
    /// Revisions start at the clock, so one of a list that was switched off never fits the next.
    pub async fn put_space_list(
        &self,
        user_id: UserId,
        list: NewSpaceList<'_>,
        replaces: Option<i64>,
    ) -> anyhow::Result<Option<i64>> {
        let now = now_ms();
        let NewSpaceList { sealed, proof_hash } = list;
        if let Some(replaces) = replaces {
            let revision = now.max(replaces.saturating_add(1));
            let updated = sqlx::query!(
                "UPDATE space_lists SET sealed = ?, proof_hash = ?, revision = ?, updated_at = ?
                 WHERE user_id = ? AND revision = ?",
                sealed,
                proof_hash,
                revision,
                now,
                user_id,
                replaces
            )
            .execute(&self.writer)
            .await?
            .rows_affected();
            return Ok((updated > 0).then_some(revision));
        }
        let inserted = sqlx::query!(
            "INSERT INTO space_lists (user_id, sealed, proof_hash, revision, updated_at)
             SELECT id, ?, ?, ?, ? FROM users WHERE id = ? AND deleted_at IS NULL
             ON CONFLICT (user_id) DO NOTHING",
            sealed,
            proof_hash,
            now,
            now,
            user_id
        )
        .execute(&self.writer)
        .await?
        .rows_affected();
        Ok((inserted > 0).then_some(now))
    }

    /// Whether there was one to delete.
    pub async fn delete_space_list(&self, user_id: UserId) -> anyhow::Result<bool> {
        let deleted = sqlx::query!("DELETE FROM space_lists WHERE user_id = ?", user_id)
            .execute(&self.writer)
            .await?
            .rows_affected();
        Ok(deleted > 0)
    }
}
