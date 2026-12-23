// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What decides whether the messages of somebody who was put out go on being deleted.

use super::super::moderation_audit::ModerationAction;
use super::{PutOut, must_be_here};
use crate::ids::UserId;
use crate::store::Store;

impl Store {
    /// Whether this account is still a member, and as a bot still has a token.
    pub async fn is_here(&self, user_id: UserId) -> anyhow::Result<bool> {
        let mut conn = self.pool.acquire().await?;
        match must_be_here(&mut conn, user_id).await {
            Ok(()) => Ok(true),
            Err(err) if err.is::<PutOut>() => Ok(false),
            Err(err) => Err(err),
        }
    }

    /// Whether a moderator let them back in since then. Signing in after a kick is not that.
    pub async fn was_let_back_since(&self, user_id: UserId, since: i64) -> anyhow::Result<bool> {
        let sql = "SELECT EXISTS (SELECT 1 FROM moderation_audit_log
                     WHERE subject_id = ? AND created_at >= ? AND action = ?)";
        Ok(sqlx::query_scalar(sql)
            .bind(user_id)
            .bind(since)
            .bind(ModerationAction::Restore.as_str())
            .fetch_one(&self.pool)
            .await?)
    }

    /// How many live messages they wrote in that time outside private conversations, counted up
    /// to `most`.
    pub async fn count_written(
        &self,
        author_id: UserId,
        (since, until): (i64, i64),
        most: i64,
    ) -> anyhow::Result<i64> {
        let sql = "SELECT COUNT(*) FROM (
                     SELECT 1 FROM channels c
                     CROSS JOIN messages m INDEXED BY messages_author_channel_window
                     WHERE c.kind != 'dm' AND m.channel_id = c.id AND m.author_id = ?
                       AND m.created_at BETWEEN ? AND ? AND m.deleted_at IS NULL
                     LIMIT ?)";
        Ok(sqlx::query_scalar(sql)
            .bind(author_id)
            .bind(since)
            .bind(until)
            .bind(most)
            .fetch_one(&self.pool)
            .await?)
    }
}
