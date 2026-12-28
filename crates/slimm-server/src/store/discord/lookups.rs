// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Small reads the Discord-compatible API needs and no native route asks for.

use std::collections::HashSet;

use uuid::Uuid;

use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::{MAX_IDS_PER_QUERY, Store};

impl Store {
    /// Which of `ids` are pinned.
    pub async fn pinned_among(&self, ids: &[MessageId]) -> anyhow::Result<HashSet<MessageId>> {
        let mut pinned = HashSet::new();
        for chunk in ids.chunks(MAX_IDS_PER_QUERY) {
            let mut query = sqlx::QueryBuilder::new(
                "SELECT message_id FROM pinned_messages WHERE message_id IN (",
            );
            let mut list = query.separated(", ");
            for id in chunk {
                list.push_bind(*id);
            }
            query.push(")");
            let rows: Vec<MessageId> = query.build_query_scalar().fetch_all(&self.pool).await?;
            pinned.extend(rows);
        }
        Ok(pinned)
    }

    /// The webhook a webhook account posts for, or posted for until it was deleted.
    pub async fn webhook_of_account(&self, user_id: UserId) -> anyhow::Result<Option<Uuid>> {
        let sql = "SELECT id FROM webhooks WHERE user_id = ?1
                   UNION ALL SELECT webhook_id FROM retired_webhooks WHERE user_id = ?1 LIMIT 1";
        Ok(sqlx::query_scalar(sql)
            .bind(user_id)
            .fetch_optional(&self.pool)
            .await?)
    }

    /// The other way round, also for a webhook that is gone.
    pub async fn account_of_webhook(&self, webhook: Uuid) -> anyhow::Result<Option<Uuid>> {
        let sql = "SELECT user_id FROM webhooks WHERE id = ?1
                   UNION ALL SELECT user_id FROM retired_webhooks WHERE webhook_id = ?1 LIMIT 1";
        Ok(sqlx::query_scalar(sql)
            .bind(webhook)
            .fetch_optional(&self.pool)
            .await?)
    }

    /// The newest message still there, for a channel's `last_message_id`.
    pub async fn newest_message_of(&self, channel: ChannelId) -> anyhow::Result<Option<MessageId>> {
        Ok(sqlx::query_scalar(
            "SELECT id FROM messages WHERE channel_id = ? AND deleted_at IS NULL
             ORDER BY seq DESC LIMIT 1",
        )
        .bind(channel)
        .fetch_optional(&self.pool)
        .await?)
    }

    /// The bot and the webhook accounts are no members; everybody listed here is.
    pub async fn is_member(&self, user_id: UserId) -> anyhow::Result<bool> {
        Ok(self.members_among(&[user_id]).await?.contains(&user_id))
    }

    /// Those of `people` who are members, by the rule of [`Store::is_member`].
    pub async fn members_among(&self, people: &[UserId]) -> anyhow::Result<HashSet<UserId>> {
        let mut members = HashSet::new();
        for chunk in people.chunks(MAX_IDS_PER_QUERY) {
            let mut query = sqlx::QueryBuilder::new(
                "SELECT u.id FROM users u WHERE u.deleted_at IS NULL AND u.is_webhook = 0
                 AND NOT EXISTS (SELECT 1 FROM space_removals r WHERE r.user_id = u.id)
                 AND NOT EXISTS (SELECT 1 FROM pending_members p WHERE p.user_id = u.id AND p.held = 1)
                 AND u.id IN (",
            );
            let mut list = query.separated(", ");
            for user in chunk {
                list.push_bind(*user);
            }
            query.push(")");
            let rows: Vec<UserId> = query.build_query_scalar().fetch_all(&self.pool).await?;
            members.extend(rows);
        }
        Ok(members)
    }

    /// Whether they are out for good, and not only until they sign in again.
    pub async fn is_banned(&self, user_id: UserId) -> anyhow::Result<bool> {
        let found: Option<i64> =
            sqlx::query_scalar("SELECT 1 FROM space_removals WHERE user_id = ? AND may_return = 0")
                .bind(user_id)
                .fetch_optional(&self.pool)
                .await?;
        Ok(found.is_some())
    }

    /// A message's place in its channel, deleted ones included, so paging past one works.
    pub async fn place_of_message(
        &self,
        channel: ChannelId,
        id: MessageId,
    ) -> anyhow::Result<Option<i64>> {
        Ok(
            sqlx::query_scalar("SELECT seq FROM messages WHERE id = ? AND channel_id = ?")
                .bind(id)
                .bind(channel)
                .fetch_optional(&self.pool)
                .await?,
        )
    }

    /// The place of the first message at or after a moment: libraries page by made-up ids.
    pub async fn place_at_time(&self, channel: ChannelId, unix_ms: i64) -> anyhow::Result<i64> {
        // Halving the channel by place needs its one index and a few dozen rows at most.
        let next = "SELECT seq, created_at FROM messages WHERE channel_id = ? AND seq >= ?
                    ORDER BY seq LIMIT 1";
        let mut conn = self.pool.acquire().await?;
        let last: Option<i64> =
            sqlx::query_scalar("SELECT MAX(seq) FROM messages WHERE channel_id = ?")
                .bind(channel)
                .fetch_one(&mut *conn)
                .await?;
        let (mut low, mut found) = (0, i64::MAX);
        let mut high = last.map_or(0, |last| last + 1);
        while low < high {
            let middle = low + (high - low) / 2;
            let row: Option<(i64, i64)> = sqlx::query_as(next)
                .bind(channel)
                .bind(middle)
                .fetch_optional(&mut *conn)
                .await?;
            match row {
                Some((seq, created_at)) if created_at < unix_ms => low = seq + 1,
                Some((seq, _)) => (found, high) = (seq, middle),
                None => high = middle,
            }
        }
        Ok(found)
    }

    /// Up to `limit` live messages after `seq`, oldest first.
    pub async fn messages_after(
        &self,
        channel: ChannelId,
        seq: i64,
        limit: i64,
    ) -> anyhow::Result<Vec<i64>> {
        Ok(sqlx::query_scalar(
            "SELECT seq FROM messages WHERE channel_id = ? AND seq > ? AND deleted_at IS NULL
             ORDER BY seq LIMIT ?",
        )
        .bind(channel)
        .bind(seq)
        .bind(limit)
        .fetch_all(&self.pool)
        .await?)
    }
}
