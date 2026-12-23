// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Letting go of the files of a bot's private answers, which no table names.

use sqlx::AssertSqlSafe;

use super::attachments::refs::held_sql;
use super::{Store, now_ms};
use crate::ids::UserId;

impl Store {
    /// Takes back what `bot` uploaded up to `uploaded_by` and an answer kept until `kept_until`,
    /// unless another answer has kept it since, or a message or anything else that
    /// is stored has it. True when nobody else uploaded the same bytes and their row is gone too.
    pub async fn release_private_file(
        &self,
        sha256: &[u8],
        bot: UserId,
        (uploaded_by, kept_until): (i64, i64),
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let held = format!("SELECT {}", held_sql("?1"));
        let held: bool = sqlx::query_scalar(AssertSqlSafe(held))
            .bind(sha256)
            .fetch_one(&mut *tx)
            .await?;
        if held {
            sqlx::query!(
                "UPDATE attachment_uploaders SET private_until = 0
                 WHERE sha256 = ? AND uploaded_by = ? AND private_until <= ?",
                sha256,
                bot,
                kept_until
            )
            .execute(&mut *tx)
            .await?;
            tx.commit().await?;
            return Ok(false);
        }
        let taken = sqlx::query!(
            "DELETE FROM attachment_uploaders
             WHERE sha256 = ? AND uploaded_by = ? AND uploaded_at <= ? AND private_until <= ?",
            sha256,
            bot,
            uploaded_by,
            kept_until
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

    /// Keeps what `bot` uploaded for as long as an answer has it: no message that is deleted
    /// takes it along until `until`, and the day after which an upload on no message goes starts
    /// anew. False when it is gone already.
    pub(crate) async fn keep_private_file(
        &self,
        sha256: &[u8],
        bot: UserId,
        until: i64,
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let kept = sqlx::query!(
            "UPDATE attachment_uploaders SET private_until = ? WHERE sha256 = ? AND uploaded_by = ?",
            until,
            sha256,
            bot
        )
        .execute(&mut *tx)
        .await?;
        let now = now_ms();
        sqlx::query!(
            "UPDATE attachments SET created_at = ? WHERE sha256 = ?",
            now,
            sha256
        )
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(kept.rows_affected() > 0)
    }
}
