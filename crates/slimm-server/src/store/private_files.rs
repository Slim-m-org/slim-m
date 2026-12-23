// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Letting go of the files of a bot's private answers, which no table names.

use sqlx::AssertSqlSafe;

use super::attachments::refs::held_sql;
use super::{Store, now_ms};
use crate::ids::UserId;

impl Store {
    /// Takes back what `bot` uploaded up to `uploaded_by`, unless a message or anything else that
    /// is stored has it. True when nobody else uploaded the same bytes and their row is gone too.
    pub async fn release_private_file(
        &self,
        sha256: &[u8],
        bot: UserId,
        uploaded_by: i64,
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let held = format!("SELECT {}", held_sql("?1"));
        let held: bool = sqlx::query_scalar(AssertSqlSafe(held))
            .bind(sha256)
            .fetch_one(&mut *tx)
            .await?;
        if held {
            return Ok(false);
        }
        let taken = sqlx::query!(
            "DELETE FROM attachment_uploaders
             WHERE sha256 = ? AND uploaded_by = ? AND uploaded_at <= ?",
            sha256,
            bot,
            uploaded_by
        )
        .execute(&mut *tx)
        .await?;
        if taken.rows_affected() == 0 {
            return Ok(false);
        }
        let deleted = sqlx::query!(
            "DELETE FROM attachments WHERE sha256 = ?1
             AND NOT EXISTS (SELECT 1 FROM attachment_uploaders WHERE sha256 = ?1)",
            sha256
        )
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(deleted.rows_affected() > 0)
    }

    /// Starts the day anew after which an upload on no message is deleted.
    pub(crate) async fn keep_upload(&self, sha256: &[u8]) -> anyhow::Result<()> {
        let now = now_ms();
        sqlx::query!(
            "UPDATE attachments SET created_at = ? WHERE sha256 = ?",
            now,
            sha256
        )
        .execute(&self.pool)
        .await?;
        Ok(())
    }
}
