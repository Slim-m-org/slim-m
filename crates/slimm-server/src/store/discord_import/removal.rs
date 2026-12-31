// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Taking a copied server out again, in blocks. What members wrote or claimed stays, and
//! with it the channel it stands in.

use futures_util::TryStreamExt;
use serde::{Deserialize, Serialize};
use slimm_discord::ids::{Kind, Snowflake};
use sqlx::{QueryBuilder, Row, Sqlite, SqliteConnection, Transaction};
use uuid::Uuid;

use super::claim_codes::forget_codes;
use super::to_column;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::forward_cascade::{ForwardCascade, cascade_to_copies};
use crate::store::{Store, Turn, now_ms};

/// Messages deleted in one transaction, so that nobody waits for long.
const AT_ONCE: i64 = 200;
/// The longest thread that goes in one write with others.
const SHORT: i64 = 100;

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
    pub is_thread: bool,
}

/// Messages that are gone, and what live clients and the file store have to hear of it.
#[derive(Debug, Default)]
pub(crate) struct Cleared {
    pub messages: u64,
    pub freed: Vec<String>,
    pub cascade: ForwardCascade,
}

/// What became of some threads.
#[derive(Debug, Default)]
pub(crate) struct TakenOut {
    pub looked_at: usize,
    pub gone: Vec<ChannelId>,
    pub left: Vec<Copied>,
    pub cleared: Cleared,
}

/// Whether message `id` came with a copied server.
pub(in crate::store) fn is_copied_message(id: Uuid, key: &[u8; 32]) -> bool {
    is_copied(id, Kind::Message, key)
}

/// Whether an id was made from one of Discord's, or because of one.
pub(super) fn is_copied(id: Uuid, kind: Kind, key: &[u8; 32]) -> bool {
    let mut made_up = *key;
    made_up[0] ^= 0xff;
    [key, &made_up]
        .iter()
        .any(|key| Snowflake::imported_from(id, kind, key).is_some())
}

/// Whether a live message without an author was written here: by a member who has since deleted
/// their account, and whose words stay.
async fn has_words_of_nobody(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    channel: ChannelId,
) -> anyhow::Result<bool> {
    let mut ids = sqlx::query_scalar::<_, Uuid>(
        "SELECT id FROM messages WHERE channel_id = ? AND author_id IS NULL AND deleted_at IS NULL",
    )
    .bind(channel)
    .fetch(conn);
    while let Some(id) = ids.try_next().await? {
        if !is_copied(id, Kind::Message, key) {
            return Ok(true);
        }
    }
    Ok(false)
}

/// Whether members put anything into a channel, or it is the last one of the Space.
async fn is_in_use(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    channel: ChannelId,
) -> anyhow::Result<bool> {
    if has_words_of_nobody(conn, key, channel).await? {
        return Ok(true);
    }
    Ok(sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM messages m WHERE m.channel_id = ?1 AND m.deleted_at IS NULL
                               AND m.author_id IS NOT NULL
                               AND NOT EXISTS (SELECT 1 FROM imported_people p WHERE p.user_id = m.author_id))
                 OR EXISTS (SELECT 1 FROM channels t JOIN messages m ON m.id = t.parent_message_id
                             WHERE m.channel_id = ?1 AND t.deleted_at IS NULL)
                 OR EXISTS (SELECT 1 FROM channels WHERE private_under = ?1 AND deleted_at IS NULL)
                 OR EXISTS (SELECT 1 FROM canvas_objects WHERE channel_id = ?1 AND deleted_at IS NULL)
                 OR EXISTS (SELECT 1 FROM installed_modules WHERE schedule_channel_id = ?1)
                 OR EXISTS (SELECT 1 FROM canvas_exports WHERE channel_id = ?1 OR source_channel_id = ?1)
                 OR NOT EXISTS (SELECT 1 FROM channels WHERE id != ?1 AND deleted_at IS NULL AND kind != 'dm'
                                   AND parent_message_id IS NULL AND private_under IS NULL
                                   AND room_owner_id IS NULL AND room_lobby_id IS NULL)",
        )
        .bind(channel)
        .fetch_one(conn)
        .await?)
}

/// Newest first, so that an answer goes before what it answers.
async fn newest_messages(
    conn: &mut SqliteConnection,
    channel: ChannelId,
    most: i64,
) -> anyhow::Result<Vec<MessageId>> {
    let ids = sqlx::query_scalar(
        "SELECT id FROM messages WHERE channel_id = ? ORDER BY seq DESC LIMIT ?",
    );
    Ok(ids.bind(channel).bind(most).fetch_all(conn).await?)
}

async fn clear(
    tx: &mut Transaction<'_, Sqlite>,
    ids: &[MessageId],
    cleared: &mut Cleared,
) -> anyhow::Result<()> {
    let cascade = cascade_to_copies(tx, ids, None, now_ms()).await?;
    let raw: Vec<Uuid> = ids.iter().map(|id| id.0).collect();
    for id in ids {
        cleared
            .freed
            .extend(crate::store::attachments::release_message_attachments(tx, *id).await?);
    }
    for head in [
        "UPDATE channels SET parent_message_id = NULL WHERE parent_message_id",
        "UPDATE messages SET reply_to_id = NULL WHERE reply_to_id",
        "DELETE FROM message_ops WHERE message_id",
        "DELETE FROM discord_id_overrides WHERE kind = 3 AND id",
    ] {
        delete_by_id(tx, head, &raw).await?;
    }
    cleared.messages += delete_by_id(tx, "DELETE FROM messages WHERE id", &raw).await?;
    cleared.cascade.deleted.extend(cascade.deleted);
    cleared.cascade.detached.extend(cascade.detached);
    Ok(())
}

async fn forget(conn: &mut SqliteConnection, channel: &Copied) -> anyhow::Result<()> {
    for sql in [
        "DELETE FROM discord_id_overrides WHERE kind = 2 AND id = ?2",
        // A thread's first message has its number written down even when it was never copied.
        "DELETE FROM discord_id_overrides WHERE kind = 3 AND snowflake = ?1
            AND NOT EXISTS (SELECT 1 FROM messages m WHERE m.id = discord_id_overrides.id)",
        "DELETE FROM discord_count_offsets WHERE channel = ?1",
        "DELETE FROM discord_channels WHERE snowflake = ?1",
        "DELETE FROM thread_members WHERE channel_id = ?2",
        "DELETE FROM thread_locks WHERE channel_id = ?2",
        "DELETE FROM private_threads WHERE channel_id = ?2",
        "DELETE FROM discord_channel_extras WHERE channel_id = ?2",
        // Threads that members had here and deleted.
        "UPDATE channels SET private_under = NULL WHERE private_under = ?2",
        "DELETE FROM channels WHERE id = ?2",
    ] {
        sqlx::query(sql)
            .bind(to_column(channel.snowflake))
            .bind(channel.id)
            .execute(&mut *conn)
            .await?;
    }
    Ok(())
}

pub(super) async fn delete_by_id(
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
    pub(crate) async fn copied_discord_server(
        &self,
    ) -> anyhow::Result<Option<(i64, String, String)>> {
        Ok(sqlx::query_as(
            "SELECT i.guild_id, i.guild_name, i.origin FROM discord_imports i
              WHERE i.guild_id IS NOT NULL
                AND EXISTS (SELECT 1 FROM discord_channels d WHERE d.guild_id = i.guild_id)
              ORDER BY i.created_at DESC LIMIT 1",
        )
        .fetch_optional(&self.pool)
        .await?)
    }

    /// Whether anybody from Discord without an account here is left, whose name can be hidden.
    pub(crate) async fn has_imported_people(&self) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM imported_people p JOIN users u ON u.id = p.user_id
                             WHERE p.is_webhook = 0 AND u.is_webhook = 1 AND u.deleted_at IS NULL)",
        )
        .fetch_one(&self.pool)
        .await?)
    }

    /// False while a copy is not over, or another removal is not.
    pub(crate) async fn begin_discord_removal(
        &self,
        Turn { mut tx, .. }: Turn,
        by: UserId,
        (guild, name): (i64, &str),
    ) -> anyhow::Result<bool> {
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
        if done {
            sqlx::query("DELETE FROM discord_gone WHERE guild_id = ?")
                .bind(guild)
                .execute(&mut *tx)
                .await?;
            forget_codes(&mut tx, None).await?;
        }
        tx.commit().await?;
        Ok(done)
    }

    pub(crate) async fn note_discord_removal(&self, done: &Removed) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_removals SET done = ?")
            .bind(serde_json::to_string(done)?)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Threads first: a message cannot go while one hangs off it.
    pub(crate) async fn copied_discord_channels(&self, guild: i64) -> anyhow::Result<Vec<Copied>> {
        let rows: Vec<(i64, ChannelId, String, bool)> = sqlx::query_as(
            "SELECT d.snowflake, d.channel_id, d.name, d.kind IN (10, 11, 12) FROM discord_channels d
              WHERE d.guild_id = ? AND d.channel_id IS NOT NULL ORDER BY d.kind NOT IN (10, 11, 12), d.snowflake",
        )
        .bind(guild)
        .fetch_all(&self.pool)
        .await?;
        let rows = rows.into_iter();
        Ok(rows
            .map(|(snowflake, id, name, is_thread)| Copied {
                snowflake: super::from_column(snowflake),
                id,
                name,
                is_thread,
            })
            .collect())
    }

    /// Closes a channel unless members put anything into it: words, or words of theirs on
    /// Discord that they claimed, a thread, something on its canvas, or a module that writes
    /// there. The last channel of a Space stays as well. False when it stays.
    pub(crate) async fn close_copied_channel(
        &self,
        key: &[u8; 32],
        channel: ChannelId,
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let is_used = is_in_use(&mut tx, key, channel).await?;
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
        let ids = newest_messages(&mut tx, channel, AT_ONCE).await?;
        let mut cleared = Cleared::default();
        if !ids.is_empty() {
            clear(&mut tx, &ids, &mut cleared).await?;
        }
        tx.commit().await?;
        Ok(cleared)
    }

    /// Takes an emptied channel out for good, with what is known of it.
    pub(crate) async fn forget_copied_channel(&self, channel: &Copied) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        forget(&mut tx, channel).await?;
        tx.commit().await?;
        Ok(())
    }

    /// Takes the first of these threads out whole, in one write: how many were looked at, and which
    /// are gone. A long one and one that members use stay for the slower way.
    pub(crate) async fn take_out_copied_threads(
        &self,
        key: &[u8; 32],
        threads: &[Copied],
    ) -> anyhow::Result<TakenOut> {
        let mut tx = self.begin_write().await?;
        let mut taken = TakenOut::default();
        for thread in threads {
            if taken.cleared.messages >= AT_ONCE as u64 {
                break;
            }
            taken.looked_at += 1;
            let ids = newest_messages(&mut tx, thread.id, SHORT + 1).await?;
            if ids.len() as i64 > SHORT || is_in_use(&mut tx, key, thread.id).await? {
                taken.left.push(thread.clone());
                continue;
            }
            if !ids.is_empty() {
                clear(&mut tx, &ids, &mut taken.cleared).await?;
            }
            forget(&mut tx, thread).await?;
            taken.gone.push(thread.id);
        }
        tx.commit().await?;
        Ok(taken)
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
            "DELETE FROM discord_forward_origins WHERE message_id = ?",
            "DELETE FROM polls WHERE message_id = ?",
            "DELETE FROM webhook_message_usernames WHERE message_id = ?",
            "DELETE FROM webhook_message_pictures WHERE message_id = ?",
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
        .execute(&self.writer)
        .await?;
        Ok(())
    }
}
