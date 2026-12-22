// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Taking a copied server out again, in blocks. What members wrote or claimed stays, and
//! with it the channel it stands in.

use serde::{Deserialize, Serialize};
use slimm_discord::ids::{Kind, Snowflake};
use sqlx::{QueryBuilder, Row, SqliteConnection};
use uuid::Uuid;

use super::to_column;
use crate::ids::{ChannelId, MessageId, RoleId, UserId};
use crate::store::forward_cascade::{ForwardCascade, cascade_to_copies};
use crate::store::{Store, now_ms};

/// Messages deleted in one transaction, so that nobody waits for long.
const AT_ONCE: i64 = 200;

/// What is gone, and what stayed because members use it.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Removed {
    pub messages: i64,
    pub channels: i64,
    pub roles: i64,
    pub emoji: i64,
    pub people: i64,
    pub channels_kept: i64,
    pub roles_kept: i64,
    /// The first names of what stayed, channels with `#` and roles with `@`.
    pub kept: Vec<String>,
}

/// Where the removal of a copied server stands.
#[derive(Debug, Clone)]
pub struct Removal {
    pub guild: i64,
    pub guild_name: String,
    pub started_at: i64,
    pub finished_at: Option<i64>,
    pub done: Removed,
}

/// A channel or thread that came from the server.
#[derive(Debug, Clone)]
pub(crate) struct Copied {
    pub snowflake: Snowflake,
    pub id: ChannelId,
    pub name: String,
}

/// Messages that are gone, and what live clients and the file store have to hear of it.
#[derive(Debug, Default)]
pub(crate) struct Cleared {
    pub messages: u64,
    pub freed: Vec<String>,
    pub cascade: ForwardCascade,
}

/// Whether an id was made from one of Discord's, or because of one.
fn is_copied(id: Uuid, kind: Kind, key: &[u8; 32]) -> bool {
    let mut made_up = *key;
    made_up[0] ^= 0xff;
    Snowflake::from_uuid(id)
        .is_some_and(|s| s.is_imported(id, kind, key) || s.is_imported(id, kind, &made_up))
}

async fn delete_by_id(
    conn: &mut SqliteConnection,
    head: &'static str,
    ids: &[Uuid],
) -> anyhow::Result<u64> {
    let mut query = QueryBuilder::new(head);
    query.push(" IN (");
    let mut list = query.separated(", ");
    for id in ids {
        list.push_bind(*id);
    }
    query.push(")");
    Ok(query.build().execute(conn).await?.rows_affected())
}

impl Store {
    pub(crate) async fn discord_removal(&self) -> anyhow::Result<Option<Removal>> {
        let row = sqlx::query(
            "SELECT guild_id, guild_name, started_at, finished_at, done FROM discord_removals",
        )
        .fetch_optional(&self.pool)
        .await?;
        let read = |row: sqlx::sqlite::SqliteRow| -> anyhow::Result<Removal> {
            Ok(Removal {
                guild: row.try_get("guild_id")?,
                guild_name: row.try_get("guild_name")?,
                started_at: row.try_get("started_at")?,
                finished_at: row.try_get("finished_at")?,
                done: serde_json::from_str(row.try_get("done")?)?,
            })
        };
        row.map(read).transpose()
    }

    /// The server a copy came from that is still here, the last one first.
    pub(crate) async fn copied_discord_server(&self) -> anyhow::Result<Option<(i64, String)>> {
        Ok(sqlx::query_as(
            "SELECT i.guild_id, i.guild_name FROM discord_imports i
              WHERE i.guild_id IS NOT NULL
                AND EXISTS (SELECT 1 FROM discord_channels d WHERE d.guild_id = i.guild_id)
              ORDER BY i.created_at DESC LIMIT 1",
        )
        .fetch_optional(&self.pool)
        .await?)
    }

    /// False while a copy is not over, or another removal is not.
    pub(crate) async fn begin_discord_removal(
        &self,
        by: UserId,
        (guild, name): (i64, &str),
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let done = sqlx::query(
            "INSERT INTO discord_removals (id, guild_id, guild_name, started_by, started_at)
             SELECT 1, ?1, ?2, ?3, ?4 WHERE NOT EXISTS
                (SELECT 1 FROM discord_imports WHERE state IN ('waiting', 'ready', 'running', 'paused'))
             ON CONFLICT DO UPDATE SET guild_id = excluded.guild_id, guild_name = excluded.guild_name,
                    started_by = excluded.started_by, started_at = excluded.started_at,
                    finished_at = NULL, done = '{}'
              WHERE discord_removals.finished_at IS NOT NULL",
        )
        .bind(guild)
        .bind(name)
        .bind(by)
        .bind(now_ms())
        .execute(&mut *tx)
        .await?
        .rows_affected()
            == 1;
        tx.commit().await?;
        Ok(done)
    }

    pub(crate) async fn note_discord_removal(&self, done: &Removed) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_removals SET done = ?")
            .bind(serde_json::to_string(done)?)
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    /// Threads first: a message cannot go while one hangs off it.
    pub(crate) async fn copied_discord_channels(&self, guild: i64) -> anyhow::Result<Vec<Copied>> {
        let rows: Vec<(i64, ChannelId, String)> = sqlx::query_as(
            "SELECT d.snowflake, d.channel_id, d.name FROM discord_channels d
              WHERE d.guild_id = ? AND d.channel_id IS NOT NULL ORDER BY d.kind NOT IN (10, 11), d.snowflake",
        )
        .bind(guild)
        .fetch_all(&self.pool)
        .await?;
        let rows = rows.into_iter();
        Ok(rows
            .map(|(snowflake, id, name)| Copied {
                snowflake: super::from_column(snowflake),
                id,
                name,
            })
            .collect())
    }

    /// Closes a channel unless members put anything into it: words, or words of theirs on
    /// Discord that they claimed, a thread, something on its canvas, or a module that writes
    /// there. The last channel of a Space stays as well. False when it stays.
    pub(crate) async fn close_copied_channel(&self, channel: ChannelId) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let is_used: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM messages m WHERE m.channel_id = ?1 AND m.deleted_at IS NULL
                               AND m.author_id IS NOT NULL
                               AND NOT EXISTS (SELECT 1 FROM imported_people p WHERE p.user_id = m.author_id))
                 OR EXISTS (SELECT 1 FROM channels t JOIN messages m ON m.id = t.parent_message_id
                             WHERE m.channel_id = ?1 AND t.deleted_at IS NULL)
                 OR EXISTS (SELECT 1 FROM canvas_objects WHERE channel_id = ?1 AND deleted_at IS NULL)
                 OR EXISTS (SELECT 1 FROM installed_modules WHERE schedule_channel_id = ?1)
                 OR EXISTS (SELECT 1 FROM canvas_exports WHERE channel_id = ?1 OR source_channel_id = ?1)
                 OR NOT EXISTS (SELECT 1 FROM channels WHERE id != ?1 AND deleted_at IS NULL AND kind != 'dm'
                                   AND parent_message_id IS NULL AND room_lobby_id IS NULL)",
        )
        .bind(channel)
        .fetch_one(&mut *tx)
        .await?;
        if !is_used {
            sqlx::query("UPDATE channels SET deleted_at = COALESCE(deleted_at, ?) WHERE id = ?")
                .bind(now_ms())
                .bind(channel)
                .execute(&mut *tx)
                .await?;
        }
        tx.commit().await?;
        Ok(!is_used)
    }

    /// Deletes some messages of a channel nobody sees any more, for good.
    pub(crate) async fn clear_copied_channel(&self, channel: ChannelId) -> anyhow::Result<Cleared> {
        let mut tx = self.begin_write().await?;
        // Newest first, so that an answer goes before what it answers.
        let ids: Vec<MessageId> = sqlx::query_scalar(
            "SELECT id FROM messages WHERE channel_id = ? ORDER BY seq DESC LIMIT ?",
        )
        .bind(channel)
        .bind(AT_ONCE)
        .fetch_all(&mut *tx)
        .await?;
        if ids.is_empty() {
            tx.commit().await?;
            return Ok(Cleared::default());
        }
        let cascade = cascade_to_copies(&mut tx, &ids, None, now_ms()).await?;
        let raw: Vec<Uuid> = ids.iter().map(|id| id.0).collect();
        let mut freed = Vec::new();
        for id in &ids {
            freed.extend(
                crate::store::attachments::release_message_attachments(&mut tx, *id).await?,
            );
        }
        for head in [
            "UPDATE channels SET parent_message_id = NULL WHERE parent_message_id",
            "UPDATE messages SET reply_to_id = NULL WHERE reply_to_id",
            "DELETE FROM message_ops WHERE message_id",
            "DELETE FROM discord_id_overrides WHERE kind = 3 AND id",
        ] {
            delete_by_id(&mut tx, head, &raw).await?;
        }
        let messages = delete_by_id(&mut tx, "DELETE FROM messages WHERE id", &raw).await?;
        tx.commit().await?;
        Ok(Cleared {
            messages,
            freed,
            cascade,
        })
    }

    /// Takes an emptied channel out for good, with what is known of it.
    pub(crate) async fn forget_copied_channel(&self, channel: &Copied) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        for sql in [
            "DELETE FROM discord_id_overrides WHERE kind = 2 AND id = ?2",
            // A thread's first message has its number written down even when it was never copied.
            "DELETE FROM discord_id_overrides WHERE kind = 3 AND snowflake = ?1
                AND NOT EXISTS (SELECT 1 FROM messages m WHERE m.id = discord_id_overrides.id)",
            "DELETE FROM discord_count_offsets WHERE channel = ?1",
            "DELETE FROM discord_channels WHERE snowflake = ?1",
            "DELETE FROM channels WHERE id = ?2",
        ] {
            sqlx::query(sql)
                .bind(to_column(channel.snowflake))
                .bind(channel.id)
                .execute(&mut *tx)
                .await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// Copied messages of a channel that stays, after the number `after`: the number of the last
    /// one looked at, and each that has to go with whether a thread hangs off it. Those of
    /// people who claimed theirs are not among them.
    pub(crate) async fn unclaimed_copied_messages(
        &self,
        key: &[u8; 32],
        channel: ChannelId,
        after: i64,
    ) -> anyhow::Result<Option<(i64, Vec<(MessageId, bool)>)>> {
        let rows: Vec<(i64, MessageId, bool)> = sqlx::query_as(
            "SELECT m.seq, m.id,
                    EXISTS (SELECT 1 FROM channels t WHERE t.parent_message_id = m.id AND t.deleted_at IS NULL)
               FROM messages m WHERE m.channel_id = ?1 AND m.deleted_at IS NULL AND m.seq > ?2
                AND (m.author_id IS NULL OR EXISTS (SELECT 1 FROM imported_people p WHERE p.user_id = m.author_id))
              ORDER BY m.seq LIMIT ?3",
        )
        .bind(channel)
        .bind(after)
        .bind(AT_ONCE)
        .fetch_all(&self.pool)
        .await?;
        let Some((last, ..)) = rows.last() else {
            return Ok(None);
        };
        let last = *last;
        let found = rows
            .into_iter()
            .filter(|(_, id, _)| is_copied(id.0, Kind::Message, key))
            .map(|(_, id, has_thread)| (id, has_thread))
            .collect();
        Ok(Some((last, found)))
    }

    /// A message that a thread of members hangs off stays, without its words and its author.
    pub(crate) async fn blank_copied_message(
        &self,
        channel: ChannelId,
        id: MessageId,
    ) -> anyhow::Result<Vec<String>> {
        let mut tx = self.begin_write().await?;
        let freed = crate::store::attachments::release_message_attachments(&mut tx, id).await?;
        for sql in [
            "UPDATE messages SET content = '', author_id = NULL WHERE id = ?",
            "DELETE FROM message_edits WHERE message_id = ?",
            "DELETE FROM message_embed_fields WHERE message_id = ?",
            "DELETE FROM message_embeds WHERE message_id = ?",
            "DELETE FROM message_components WHERE message_id = ?",
            "DELETE FROM message_forwards WHERE message_id = ?",
            "DELETE FROM polls WHERE message_id = ?",
            "DELETE FROM webhook_message_usernames WHERE message_id = ?",
            "DELETE FROM imported_message_extras WHERE message_id = ?",
            "DELETE FROM imported_reactions WHERE message_id = ?",
            "DELETE FROM discord_import_files WHERE message_id = ?",
        ] {
            sqlx::query(sql).bind(id).execute(&mut *tx).await?;
        }
        let now = now_ms();
        crate::store::message_ops::insert_message_op(&mut tx, channel, id, "edit", None, now)
            .await?;
        tx.commit().await?;
        Ok(freed)
    }

    /// A channel that stays is read again whole by a later copy, and what went now comes back.
    pub(crate) async fn keep_copied_channel(
        &self,
        channel: &Copied,
        removed_since: i64,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_channels SET revived_at = COALESCE(revived_at, ?),
                    state = CASE WHEN state = 'done' THEN 'checking' ELSE state END WHERE snowflake = ?",
        )
        .bind(removed_since)
        .bind(to_column(channel.snowflake))
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    /// Copied categories that hold no channel any more.
    pub(crate) async fn empty_copied_categories(
        &self,
        key: &[u8; 32],
    ) -> anyhow::Result<Vec<crate::ids::ChannelCategoryId>> {
        let ids: Vec<crate::ids::ChannelCategoryId> = sqlx::query_scalar(
            "SELECT id FROM channel_categories g WHERE NOT EXISTS
                (SELECT 1 FROM channels c WHERE c.category_id = g.id AND c.deleted_at IS NULL)",
        )
        .fetch_all(&self.pool)
        .await?;
        let ids = ids.into_iter();
        Ok(ids
            .filter(|id| is_copied(id.0, Kind::Channel, key))
            .collect())
    }

    pub(crate) async fn forget_copied_category(
        &self,
        id: crate::ids::ChannelCategoryId,
    ) -> anyhow::Result<()> {
        self.delete_category(id).await?;
        let mut tx = self.begin_write().await?;
        for sql in [
            "UPDATE channels SET category_id = NULL WHERE category_id = ?",
            "DELETE FROM discord_id_overrides WHERE kind = 2 AND id = ?",
            "DELETE FROM channel_categories WHERE id = ?",
        ] {
            sqlx::query(sql).bind(id).execute(&mut *tx).await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// Copied roles, and whether a member has each.
    pub(crate) async fn copied_roles(
        &self,
        key: &[u8; 32],
    ) -> anyhow::Result<Vec<(RoleId, String, bool)>> {
        let rows: Vec<(RoleId, String, bool)> = sqlx::query_as(
            "SELECT r.id, r.name, EXISTS (SELECT 1 FROM member_roles m JOIN users u ON u.id = m.user_id
                                           WHERE m.role_id = r.id AND u.is_webhook = 0 AND u.deleted_at IS NULL)
               FROM roles r WHERE r.is_everyone = 0 AND r.is_bots_role = 0 ORDER BY r.position DESC",
        )
        .fetch_all(&self.pool)
        .await?;
        let rows = rows.into_iter();
        Ok(rows
            .filter(|(id, ..)| is_copied(id.0, Kind::Role, key))
            .collect())
    }

    pub(crate) async fn forget_discord_number(&self, kind: Kind, id: Uuid) -> anyhow::Result<()> {
        sqlx::query("DELETE FROM discord_id_overrides WHERE kind = ? AND id = ?")
            .bind(kind as i64)
            .bind(id)
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    /// Copied people without a message that is still here, some at a time. Their deleted ones
    /// do not name them any more.
    pub(crate) async fn forget_some_copied_people(&self) -> anyhow::Result<Vec<UserId>> {
        let mut tx = self.begin_write().await?;
        let ids: Vec<Uuid> = sqlx::query_scalar(
            "SELECT p.user_id FROM imported_people p JOIN users u ON u.id = p.user_id
              WHERE u.is_webhook = 1
                AND NOT EXISTS (SELECT 1 FROM messages m WHERE m.author_id = p.user_id AND m.deleted_at IS NULL)
              LIMIT 100",
        )
        .fetch_all(&mut *tx)
        .await?;
        if ids.is_empty() {
            tx.commit().await?;
            return Ok(Vec::new());
        }
        for head in [
            "UPDATE messages SET author_id = NULL WHERE author_id",
            "DELETE FROM message_repost_authors WHERE author_id",
            "DELETE FROM channel_overwrites WHERE target_type = 'member' AND target_id",
            "DELETE FROM category_overwrites WHERE target_type = 'member' AND target_id",
            "DELETE FROM discord_id_overrides WHERE kind = 4 AND id",
            "DELETE FROM users WHERE id",
        ] {
            delete_by_id(&mut tx, head, &ids).await?;
        }
        tx.commit().await?;
        Ok(ids.into_iter().map(UserId).collect())
    }

    /// Whatever is left in the tables of the copy. What was asked to stay away stays away.
    pub(crate) async fn end_discord_removal(&self, guild: i64) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        sqlx::query("DELETE FROM discord_imports WHERE guild_id = ?")
            .bind(guild)
            .execute(&mut *tx)
            .await?;
        sqlx::query("DELETE FROM discord_id_overrides WHERE kind = ? AND snowflake = ?")
            .bind(Kind::Guild as i64)
            .bind(guild)
            .execute(&mut *tx)
            .await?;
        // Those that never got a channel here.
        sqlx::query("DELETE FROM discord_channels WHERE guild_id = ? AND channel_id IS NULL")
            .bind(guild)
            .execute(&mut *tx)
            .await?;
        let others: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM discord_channels WHERE guild_id != ?)",
        )
        .bind(guild)
        .fetch_one(&mut *tx)
        .await?;
        if !others {
            for sql in ["DELETE FROM discord_objects", "DELETE FROM discord_members"] {
                sqlx::query(sql).execute(&mut *tx).await?;
            }
        }
        sqlx::query("UPDATE discord_removals SET finished_at = ?")
            .bind(now_ms())
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        Ok(())
    }
}
