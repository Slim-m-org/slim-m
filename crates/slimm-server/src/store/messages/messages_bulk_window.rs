// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Selecting one author's recent live messages in a channel, for
//! `http/messages_bulk_window.rs`'s window-based sibling of
//! [`Store::bulk_delete_messages`].
//!
//! Kept apart from `messages_bulk.rs` for the same reason that file is
//! already split from `messages.rs`: a second, differently-shaped selection
//! reads as an aside next to the id-list one rather than a natural growth of
//! it. The write path itself is not duplicated - this module only turns a
//! `(channel, author, since)` predicate into an id list, and hands that
//! straight to [`Store::bulk_delete_messages`].

use super::super::Store;
use crate::ids::{ChannelId, MessageId, UserId};

impl Store {
    /// Ids of `author_id`'s live messages in `channel_id` created from `since_ms` to
    /// `until_ms`, both included, at most `limit` of them.
    ///
    /// `limit` is deliberately the caller's cap plus one: asking for one more
    /// row than the caller intends to allow is how it tells "matched exactly
    /// the cap" apart from "matched over it" without a separate `COUNT(*)`
    /// query, so a refusal can be a refusal rather than a silent truncation
    /// to the first `limit` rows.
    ///
    /// Seeks `messages_author_channel_window`
    /// (`channel_id, author_id, created_at WHERE deleted_at IS NULL`, added
    /// by migration 0054) rather than either index that predates it:
    /// `messages_channel_live` has no author column, and `messages_author`
    /// has no channel or time column, so together they still leave this
    /// predicate unindexed. Pinned with `INDEXED BY` because the unfiltered
    /// `messages_author_channel_sent` (0099) matches the same keys and the planner may pick it.
    /// Proved by `tests/it_infra/messages_bulk_window_index_plan.rs`.
    pub async fn message_ids_by_author_since(
        &self,
        channel_id: ChannelId,
        author_id: UserId,
        (since_ms, until_ms): (i64, i64),
        limit: i64,
    ) -> anyhow::Result<Vec<MessageId>> {
        let ids = sqlx::query_scalar!(
            r#"SELECT id AS "id!: MessageId" FROM messages
                 INDEXED BY messages_author_channel_window
               WHERE channel_id = ? AND author_id = ? AND created_at BETWEEN ? AND ?
                 AND deleted_at IS NULL
               LIMIT ?"#,
            channel_id,
            author_id,
            since_ms,
            until_ms,
            limit,
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(ids)
    }

    /// The channels `author_id` has live messages in since then, private conversations left out.
    pub async fn channels_written_in(
        &self,
        author_id: UserId,
        since_ms: i64,
    ) -> anyhow::Result<Vec<ChannelId>> {
        let channels = sqlx::query_scalar!(
            r#"SELECT c.id AS "id!: ChannelId" FROM channels c
               WHERE c.kind != 'dm' AND EXISTS (
                 SELECT 1 FROM messages m INDEXED BY messages_author_channel_window
                 WHERE m.channel_id = c.id AND m.author_id = ? AND m.created_at >= ?
                   AND m.deleted_at IS NULL)"#,
            author_id,
            since_ms
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(channels)
    }
}
