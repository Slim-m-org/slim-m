// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The member a bot's message quotes or re-posts, so blocks cover the repost.

use std::collections::{HashMap, HashSet};

use sqlx::Row;

use crate::arrange::Arrange as _;
use crate::ids::{MessageId, UserId};
use crate::store::{MAX_IDS_PER_QUERY, Store};

impl Store {
    /// Whether `user_id` is a live person, the only kind a repost may name.
    pub async fn is_live_person(&self, user_id: UserId) -> anyhow::Result<bool> {
        let found = sqlx::query(
            "SELECT 1 FROM users WHERE id = ? AND deleted_at IS NULL AND is_bot = 0 AND is_webhook = 0",
        )
        .bind(user_id)
        .fetch_optional(&self.pool)
        .await?;
        Ok(found.is_some())
    }

    /// Records whose words `message_id` re-posts. Written once, with the message.
    pub async fn set_repost_author(
        &self,
        message_id: MessageId,
        author_id: UserId,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT OR IGNORE INTO message_repost_authors (message_id, author_id) VALUES (?, ?)",
        )
        .bind(message_id)
        .bind(author_id)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// The member `message_id` re-posts, or `None`. The live frames and push read it per message.
    pub async fn repost_author(&self, message_id: MessageId) -> anyhow::Result<Option<UserId>> {
        let row = sqlx::query("SELECT author_id FROM message_repost_authors WHERE message_id = ?")
            .bind(message_id)
            .fetch_optional(&self.pool)
            .await?;
        Ok(row.map(|r| r.try_get("author_id")).transpose()?)
    }

    /// The re-posted member of each of `message_ids` that has one; list, search and sync use this.
    pub async fn repost_authors_for_messages(
        &self,
        message_ids: &[MessageId],
    ) -> anyhow::Result<HashMap<MessageId, UserId>> {
        let mut authors = HashMap::new();
        for chunk in message_ids.chunks(MAX_IDS_PER_QUERY) {
            let mut builder = sqlx::QueryBuilder::new(
                "SELECT message_id, author_id FROM message_repost_authors WHERE message_id IN (",
            );
            let mut separated = builder.separated(", ");
            for id in chunk {
                separated.push_bind(*id);
            }
            builder.push(")");
            for row in builder.build().fetch_all(&self.pool).await? {
                authors.insert(row.try_get("message_id")?, row.try_get("author_id")?);
            }
        }
        Ok(authors)
    }

    /// Drops the reposted member from `authors` once their account is deleted, unless `viewer` blocked them.
    /// Mirrors a message's own `author_id`: the id survives only where it keeps a block working.
    pub async fn anonymize_deleted_repost_authors(
        &self,
        viewer: UserId,
        authors: &mut HashMap<MessageId, UserId>,
    ) -> anyhow::Result<()> {
        let mut candidates: Vec<UserId> = authors.values().copied().collect();
        candidates.arrange();
        candidates.dedup();
        let gone = self.deleted_unblocked_among(viewer, &candidates).await?;
        authors.retain(|_, author| !gone.contains(author));
        Ok(())
    }

    /// [`Self::anonymize_deleted_repost_authors`] for the one message of a live frame.
    pub async fn repost_author_for_viewer(
        &self,
        viewer: UserId,
        author: Option<UserId>,
    ) -> anyhow::Result<Option<UserId>> {
        let Some(author) = author else {
            return Ok(None);
        };
        let gone = self.deleted_unblocked_among(viewer, &[author]).await?;
        Ok((!gone.contains(&author)).then_some(author))
    }

    async fn deleted_unblocked_among(
        &self,
        viewer: UserId,
        candidates: &[UserId],
    ) -> anyhow::Result<HashSet<UserId>> {
        let mut gone = HashSet::new();
        for chunk in candidates.chunks(MAX_IDS_PER_QUERY) {
            let mut builder = sqlx::QueryBuilder::new(
                "SELECT u.id FROM users u WHERE u.deleted_at IS NOT NULL \
                 AND NOT EXISTS (SELECT 1 FROM user_blocks b WHERE b.blocker_id = ",
            );
            builder.push_bind(viewer);
            builder.push(" AND b.blocked_id = u.id) AND u.id IN (");
            let mut separated = builder.separated(", ");
            for id in chunk {
                separated.push_bind(*id);
            }
            builder.push(")");
            for row in builder.build().fetch_all(&self.pool).await? {
                gone.insert(row.try_get::<UserId, _>("id")?);
            }
        }
        Ok(gone)
    }
}
