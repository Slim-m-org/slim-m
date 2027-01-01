// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A member's groups as the DM list shows them.

use sqlx::QueryBuilder;

use super::GroupDmError;
use crate::ids::{ChannelId, UserId};
use crate::store::dms::{DmConversation, GroupDm};
use crate::store::{Store, User};

impl Store {
    /// The caller's conversation row for one group, as the DM list shows it.
    pub async fn group_dm_conversation(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
    ) -> Result<DmConversation, GroupDmError> {
        self.list_group_conversations(user_id)
            .await?
            .into_iter()
            .find(|(_, conversation)| conversation.channel_id == channel_id)
            .map(|(_, conversation)| conversation)
            .ok_or(GroupDmError::NotFound)
    }

    /// The caller's groups with their rosters and unread counts, with each one's last activity.
    pub(in crate::store) async fn list_group_conversations(
        &self,
        user_id: UserId,
    ) -> anyhow::Result<Vec<(i64, DmConversation)>> {
        let rows = sqlx::query!(
            r#"SELECT g.channel_id AS "channel_id!: ChannelId",
                      c.created_at AS "created_at!",
                      c.name AS "name!",
                      COALESCE(
                          (SELECT m.created_at FROM messages m
                           WHERE m.channel_id = g.channel_id AND m.deleted_at IS NULL
                           ORDER BY m.seq DESC LIMIT 1),
                          c.created_at
                      ) AS "activity_at!: i64"
               FROM group_dm_members g
               JOIN channels c ON c.id = g.channel_id AND c.deleted_at IS NULL
               WHERE g.user_id = ?"#,
            user_id
        )
        .fetch_all(&self.pool)
        .await?;
        if rows.is_empty() {
            return Ok(Vec::new());
        }

        let channel_ids: Vec<ChannelId> = rows.iter().map(|row| row.channel_id).collect();
        let rosters = self.group_rosters(&channel_ids).await?;
        let everyone: Vec<UserId> = rosters.iter().map(|(_, user)| *user).collect();
        let profiles: std::collections::HashMap<UserId, User> = self
            .user_profiles(&everyone)
            .await?
            .into_iter()
            .map(|user| (user.id, user))
            .collect();
        let unread = self.unread_counts(user_id, &channel_ids).await?;

        let mut conversations = Vec::with_capacity(rows.len());
        for row in rows {
            let members: Vec<User> = rosters
                .iter()
                .filter(|(channel, _)| *channel == row.channel_id)
                .filter_map(|(_, member)| profiles.get(member).cloned())
                .collect();
            let Some(other) = members
                .iter()
                .find(|member| member.id != user_id)
                .or(members.first())
                .cloned()
            else {
                continue;
            };
            conversations.push((
                row.activity_at,
                DmConversation {
                    channel_id: row.channel_id,
                    other,
                    unread: unread.get(&row.channel_id).copied().unwrap_or(0),
                    created_at: row.created_at,
                    group: Some(GroupDm {
                        name: (!row.name.is_empty()).then_some(row.name),
                        members,
                    }),
                },
            ));
        }
        Ok(conversations)
    }

    /// `(channel, member)` for every roster row of `channel_ids`, oldest member first.
    async fn group_rosters(
        &self,
        channel_ids: &[ChannelId],
    ) -> anyhow::Result<Vec<(ChannelId, UserId)>> {
        use sqlx::Row;
        let mut rosters = Vec::new();
        for chunk in channel_ids.chunks(crate::store::MAX_IDS_PER_QUERY) {
            let mut builder = QueryBuilder::new(
                "SELECT channel_id, user_id FROM group_dm_members WHERE channel_id IN (",
            );
            let mut separated = builder.separated(", ");
            for id in chunk {
                separated.push_bind(*id);
            }
            builder.push(") ORDER BY joined_at, user_id");
            for row in builder.build().fetch_all(&self.pool).await? {
                rosters.push((row.try_get("channel_id")?, row.try_get("user_id")?));
            }
        }
        Ok(rosters)
    }
}
