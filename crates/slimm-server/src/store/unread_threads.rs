// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The threads with something new for one person, which the channel list shows under their channels.

use super::Store;
use super::read_state::UNREAD_COUNT_CAP;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::permissions::Permissions;

/// The most threads one answer holds, newest activity first.
pub const MAX_UNREAD_THREADS: usize = 200;

/// Characters of the parent message carried as the thread's title.
const TITLE_CHARS: i64 = 200;

/// One thread with unread replies.
pub struct UnreadThread {
    pub thread_channel_id: ChannelId,
    pub parent_channel_id: ChannelId,
    pub parent_message_id: MessageId,
    pub parent_content: String,
    pub parent_author_id: Option<UserId>,
    pub unread_count: i64,
    pub mention_count: i64,
    pub first_unread_message_id: MessageId,
    pub latest_seq: i64,
    pub last_reply_at: i64,
}

impl Store {
    /// Public threads `viewer` wrote the parent of, replied in, was asked into or was mentioned in,
    /// which hold replies `viewer` has not read, in channels `viewer` can still see.
    ///
    /// One statement whatever the number of channels. Leaving a thread ends it until the person
    /// writes there again or is mentioned. Replies by someone `viewer` blocked do not count.
    pub async fn unread_threads(&self, viewer: UserId) -> anyhow::Result<Vec<UnreadThread>> {
        use sqlx::Row;

        // ?1 viewer, ?2 count cap, ?3 title length. The viewer's own threads are picked first, so only their replies are read.
        let rows = sqlx::query(
            "WITH named_in AS MATERIALIZED (
               SELECT DISTINCT w.channel_id FROM message_mentions mm
               CROSS JOIN messages w ON w.id = mm.message_id
               WHERE mm.user_id = ?1 AND w.deleted_at IS NULL
             ),
             open_threads AS (
               SELECT c.id AS thread_id, pm.id AS parent_id, pm.channel_id AS parent_channel_id,
                      pm.author_id AS parent_author_id, substr(pm.content, 1, ?3) AS parent_content,
                      COALESCE(
                        (SELECT rs.last_read_seq FROM read_states rs
                          WHERE rs.channel_id = c.id AND rs.user_id = ?1),
                        (SELECT h.read_to FROM copied_history h WHERE h.channel_id = c.id),
                        0) AS read_to
               FROM channels c CROSS JOIN messages pm ON pm.id = c.parent_message_id
               WHERE c.parent_message_id IS NOT NULL AND c.deleted_at IS NULL
                 AND c.private_under IS NULL AND pm.deleted_at IS NULL
                 AND (pm.author_id = ?1
                  OR EXISTS (SELECT 1 FROM messages w INDEXED BY messages_author_channel_sent
                              WHERE w.channel_id = c.id AND w.author_id = ?1)
                  OR EXISTS (SELECT 1 FROM thread_members tm
                              WHERE tm.channel_id = c.id AND tm.user_id = ?1)
                  OR EXISTS (SELECT 1 FROM message_mentions mm
                              WHERE mm.user_id = ?1 AND mm.message_id = pm.id)
                  OR c.id IN (SELECT channel_id FROM named_in))
             ),
             unread AS (
               SELECT t.*, m.id AS message_id, m.seq AS seq,
                      EXISTS (SELECT 1 FROM message_mentions mm
                               WHERE mm.user_id = ?1 AND mm.message_id = m.id) AS mentioned
               FROM open_threads t CROSS JOIN messages m
                 ON m.channel_id = t.thread_id AND m.seq > t.read_to AND m.deleted_at IS NULL
               WHERE (m.author_id IS NULL OR (m.author_id != ?1 AND NOT EXISTS (
                        SELECT 1 FROM user_blocks b
                         WHERE b.blocker_id = ?1 AND b.blocked_id = m.author_id)))
             )
             SELECT thread_id, parent_id, parent_channel_id, parent_author_id, parent_content,
                    MIN(COUNT(*), ?2) AS unread_count,
                    MIN(SUM(mentioned), ?2) AS mention_count,
                    message_id AS first_unread_id,
                    MIN(seq) AS first_seq,
                    (SELECT MAX(x.seq) FROM messages x
                      WHERE x.channel_id = u.thread_id AND x.deleted_at IS NULL) AS latest_seq,
                    (SELECT x.created_at FROM messages x
                      WHERE x.channel_id = u.thread_id AND x.deleted_at IS NULL
                      ORDER BY x.seq DESC LIMIT 1) AS last_reply_at
             FROM unread u
             GROUP BY thread_id
             HAVING SUM(mentioned) > 0 OR NOT EXISTS (
               SELECT 1 FROM thread_members tm
                WHERE tm.channel_id = u.thread_id AND tm.user_id = ?1
                  AND tm.left_at IS NOT NULL
                  AND tm.left_at >= COALESCE((SELECT MAX(w.created_at)
                       FROM messages w INDEXED BY messages_author_channel_sent
                       WHERE w.channel_id = u.thread_id AND w.author_id = ?1), -1))
             ORDER BY last_reply_at DESC, thread_id DESC",
        )
        .bind(viewer)
        .bind(UNREAD_COUNT_CAP)
        .bind(TITLE_CHARS)
        .fetch_all(&self.pool)
        .await?;

        let mut threads = Vec::with_capacity(rows.len());
        for row in rows {
            threads.push(UnreadThread {
                thread_channel_id: row.try_get("thread_id")?,
                parent_channel_id: row.try_get("parent_channel_id")?,
                parent_message_id: row.try_get("parent_id")?,
                parent_content: row.try_get("parent_content")?,
                parent_author_id: row.try_get("parent_author_id")?,
                unread_count: row.try_get("unread_count")?,
                mention_count: row.try_get("mention_count")?,
                first_unread_message_id: row.try_get("first_unread_id")?,
                latest_seq: row.try_get("latest_seq")?,
                last_reply_at: row.try_get("last_reply_at")?,
            });
        }

        let mut parents: Vec<ChannelId> = threads.iter().map(|t| t.parent_channel_id).collect();
        parents.sort_unstable();
        parents.dedup();
        let granted = self.permissions_in_channels(viewer, &parents).await?;
        threads.retain(|t| {
            granted
                .get(&t.parent_channel_id)
                .is_some_and(|p| p.contains(Permissions::VIEW_CHANNEL))
        });
        threads.truncate(MAX_UNREAD_THREADS);
        Ok(threads)
    }
}
