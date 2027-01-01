// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The caller's direct conversations, pairs and groups together, newest activity first.

use std::collections::HashMap;

use super::DmConversation;
use crate::arrange::Arrange as _;
use crate::ids::{ChannelId, UserId};
use crate::store::{Store, User};

impl Store {
    /// The caller's DM conversations, most recently active first. A
    /// conversation whose other participant has been deleted is omitted
    /// rather than shown with nothing to render for them, and so is one the
    /// caller has hidden (`dm_hides`, 0057_dm_hides.sql) - unless it has
    /// picked up new activity since, which is what brings a closed DM back
    /// on its own rather than silently dropping whatever the other person
    /// sends next.
    ///
    /// Activity is the newest live message's `created_at`, found by seeking
    /// `ORDER BY seq DESC LIMIT 1` rather than `MAX(created_at)`: both are
    /// allocated in the same transaction so the answers are identical, but
    /// only the seq form can use `messages_channel_live` as a single-row
    /// seek - the MAX form scanned every live message in the channel, per
    /// conversation, on a table nothing ever sweeps (measured at ~7,700x
    /// slower by the 2026-08-11 review at 200k rows). `tests/it_chat/dm_activity.rs`
    /// pins both the plan and the equivalence. The hide filter is applied in
    /// an outer query rather than folded into the same `WHERE` as the pair
    /// match, because SQLite cannot see a `SELECT`-list alias (`activity_at`)
    /// from its own `WHERE` clause.
    pub async fn list_dm_conversations(
        &self,
        user_id: UserId,
    ) -> anyhow::Result<Vec<DmConversation>> {
        let mut conversations = self.list_pair_conversations(user_id).await?;
        conversations.extend(self.list_group_conversations(user_id).await?);
        // Stable, so two conversations active in the same millisecond keep their query order.
        conversations.arrange_by_key(|(activity_at, _)| std::cmp::Reverse(*activity_at));
        Ok(conversations.into_iter().map(|(_, c)| c).collect())
    }

    async fn list_pair_conversations(
        &self,
        user_id: UserId,
    ) -> anyhow::Result<Vec<(i64, DmConversation)>> {
        let rows = sqlx::query!(
            r#"SELECT channel_id AS "channel_id!: ChannelId",
                      other_id AS "other_id!: UserId",
                      created_at AS "created_at!",
                      activity_at AS "activity_at!: i64"
               FROM (
                   SELECT d.channel_id AS channel_id,
                          CASE WHEN d.user_a = ? THEN d.user_b ELSE d.user_a END AS other_id,
                          c.created_at AS created_at,
                          COALESCE(
                              (SELECT m.created_at FROM messages m
                               WHERE m.channel_id = d.channel_id AND m.deleted_at IS NULL
                               ORDER BY m.seq DESC LIMIT 1),
                              c.created_at
                          ) AS activity_at,
                          h.hidden_at AS hidden_at
                   FROM dm_channels d
                   JOIN channels c ON c.id = d.channel_id AND c.deleted_at IS NULL
                   LEFT JOIN dm_hides h ON h.channel_id = d.channel_id AND h.user_id = ?
                   WHERE d.user_a = ? OR d.user_b = ?
               )
               WHERE hidden_at IS NULL OR hidden_at < activity_at
               ORDER BY "activity_at!: i64" DESC"#,
            user_id,
            user_id,
            user_id,
            user_id
        )
        .fetch_all(&self.pool)
        .await?;

        // One profile fetch and one unread count for the whole list, not a pair per conversation; see SRV3.
        let other_ids: Vec<UserId> = rows.iter().map(|row| row.other_id).collect();
        let channel_ids: Vec<ChannelId> = rows.iter().map(|row| row.channel_id).collect();
        let profiles: HashMap<UserId, User> = self
            .user_profiles(&other_ids)
            .await?
            .into_iter()
            .map(|user| (user.id, user))
            .collect();
        let unread = self.unread_counts(user_id, &channel_ids).await?;

        let mut conversations = Vec::with_capacity(rows.len());
        for row in rows {
            // A missing profile is a since-deleted other account, skipped as the per-row None was.
            let Some(other) = profiles.get(&row.other_id).cloned() else {
                continue;
            };
            conversations.push((
                row.activity_at,
                DmConversation {
                    channel_id: row.channel_id,
                    other,
                    // Absent from the map means nothing unread; see unread_counts.
                    unread: unread.get(&row.channel_id).copied().unwrap_or(0),
                    created_at: row.created_at,
                    group: None,
                },
            ));
        }
        Ok(conversations)
    }
}
