// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the check pass needs: which messages are here, and putting right what is not.

use std::collections::HashMap;

use slimm_discord::ids::{Kind, Snowflake};
use sqlx::{QueryBuilder, Row};
use uuid::Uuid;

use super::counts::{Uneven, write_uneven};
use super::pages::{PlacedMessage, Target, insert_messages};
use super::places::{between, not_before};
use super::{SEQ_STEP, to_column};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::{MessageDeletion, Store, now_ms};

/// A copied message as it stands here.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Held {
    pub seq: i64,
    pub edited_at: Option<i64>,
    pub deleted_at: Option<i64>,
    /// Without text, files, cards and buttons.
    pub is_blank: bool,
}

/// Messages of a hole written in one transaction.
const FILLED_AT_ONCE: usize = 200;

/// The message next to a hole, on its older side.
pub(crate) struct Below {
    pub id: MessageId,
    pub seq: i64,
    pub created_at: i64,
    pub is_live: bool,
}

impl Store {
    pub(crate) async fn held_discord_messages(
        &self,
        ids: &[Uuid],
    ) -> anyhow::Result<HashMap<Uuid, Held>> {
        if ids.is_empty() {
            return Ok(HashMap::new());
        }
        let mut query = QueryBuilder::new(
            "SELECT id, seq, edited_at, deleted_at, content = ''
                AND NOT EXISTS (SELECT 1 FROM message_attachments a WHERE a.message_id = m.id)
                AND NOT EXISTS (SELECT 1 FROM discord_import_files f WHERE f.message_id = m.id)
                AND NOT EXISTS (SELECT 1 FROM message_embeds e WHERE e.message_id = m.id)
                AND NOT EXISTS (SELECT 1 FROM message_components c WHERE c.message_id = m.id) AS is_blank
               FROM messages m WHERE id IN (",
        );
        let mut list = query.separated(", ");
        for id in ids {
            list.push_bind(*id);
        }
        query.push(")");
        let rows = query.build().fetch_all(&self.pool).await?;
        rows.iter()
            .map(|row| {
                let held = Held {
                    seq: row.try_get("seq")?,
                    edited_at: row.try_get("edited_at")?,
                    deleted_at: row.try_get("deleted_at")?,
                    is_blank: row.try_get("is_blank")?,
                };
                Ok((row.try_get("id")?, held))
            })
            .collect()
    }

    /// Which of these are neither here nor known to be left out. One deleted here still is here.
    pub(crate) async fn lost_discord_messages(
        &self,
        key: &[u8; 32],
        channel: Snowflake,
        messages: &[Snowflake],
    ) -> anyhow::Result<Vec<Snowflake>> {
        let mut lost = Vec::new();
        for some in messages.chunks(FILLED_AT_ONCE) {
            let mut query = QueryBuilder::new("SELECT column1 FROM (");
            query.push_values(some, |mut row, message| {
                row.push_bind(to_column(*message))
                    .push_bind(message.imported_uuid(Kind::Message, key));
            });
            query.push(
                ") WHERE NOT EXISTS (SELECT 1 FROM messages WHERE id = column2)
                    AND NOT EXISTS (SELECT 1 FROM discord_count_offsets WHERE item = column1 AND channel = ",
            );
            query.push_bind(to_column(channel)).push(")");
            let found: Vec<i64> = query.build_query_scalar().fetch_all(&self.pool).await?;
            lost.extend(found.into_iter().map(|id| Snowflake(id as u64)));
        }
        Ok(lost)
    }

    /// Live messages with a number between these two, both left out.
    pub(crate) async fn discord_messages_between(
        &self,
        channel: ChannelId,
        low: i64,
        high: i64,
    ) -> anyhow::Result<Vec<MessageId>> {
        Ok(sqlx::query_scalar(
            "SELECT id FROM messages WHERE channel_id = ? AND seq > ? AND seq < ? AND deleted_at IS NULL",
        )
        .bind(channel)
        .bind(low)
        .bind(high)
        .fetch_all(&self.pool)
        .await?)
    }

    /// The last message with a number below `high`, deleted or not.
    pub(crate) async fn next_message_below(
        &self,
        channel: ChannelId,
        high: i64,
    ) -> anyhow::Result<Option<Below>> {
        let row = sqlx::query(
            "SELECT id, seq, created_at, deleted_at IS NULL AS is_live FROM messages
              WHERE channel_id = ? AND seq < ? ORDER BY seq DESC LIMIT 1",
        )
        .bind(channel)
        .bind(high)
        .fetch_optional(&self.pool)
        .await?;
        let read = |row: sqlx::sqlite::SqliteRow| -> anyhow::Result<Below> {
            Ok(Below {
                id: row.try_get("id")?,
                seq: row.try_get("seq")?,
                created_at: row.try_get("created_at")?,
                is_live: row.try_get("is_live")?,
            })
        };
        row.map(read).transpose()
    }

    /// Fits missing messages, newest first, in before the number `high`: after `low`, or down to
    /// the oldest one here. Returns how many had room and were not here yet.
    pub(crate) async fn fill_discord_hole(
        &self,
        key: &[u8; 32],
        channel: (Snowflake, ChannelId),
        (low, high): (Option<i64>, i64),
        messages: &[(PlacedMessage, Option<UserId>)],
    ) -> anyhow::Result<usize> {
        let here: Vec<(i64, i64)> = sqlx::query_as(
            "SELECT seq, created_at FROM messages WHERE channel_id = ? AND seq > ? AND seq < ? ORDER BY seq",
        )
        .bind(channel.1)
        .bind(low.unwrap_or(0))
        .bind(high)
        .fetch_all(&self.pool)
        .await?;
        let low = low.unwrap_or_else(|| {
            let oldest = here.first().map_or(high, |(seq, _)| *seq);
            oldest - (messages.len() as i64 + 1) * SEQ_STEP
        });
        let times: Vec<i64> = messages.iter().rev().map(|(m, _)| m.created_at).collect();
        let placed: Vec<_> = between((low, high), &here, &times)
            .into_iter()
            .zip(messages.iter().rev())
            .filter_map(|(seq, (message, author))| Some((seq?, message, *author)))
            .collect();
        let target = Target {
            key,
            channel: channel.0,
            channel_id: channel.1,
        };
        let mut added = 0;
        // A hole can be larger than one statement, and than anybody should wait for.
        for some in placed.chunks(FILLED_AT_ONCE) {
            let mut tx = self.begin_write().await?;
            let now = insert_messages(&mut tx, &target, some).await?;
            count_added(&mut tx, key, channel.0, (messages, now)).await?;
            tx.commit().await?;
            added += now;
        }
        Ok(added)
    }

    /// Adds what was said since the walk began, oldest first, after everything that is here.
    /// What was said here meanwhile keeps its place, so a message from before it shows its time.
    pub(crate) async fn append_discord_messages(
        &self,
        key: &[u8; 32],
        channel: (Snowflake, ChannelId),
        messages: &[(PlacedMessage, Option<UserId>)],
        top: Option<Snowflake>,
    ) -> anyhow::Result<usize> {
        let mut tx = self.begin_write().await?;
        let count = messages.len() as i64;
        let next: i64 = sqlx::query_scalar(
            "UPDATE channel_seq_counters SET next_seq = next_seq + ? WHERE channel_id = ? AND stream = 'message'
             RETURNING next_seq",
        )
        .bind(count)
        .bind(channel.1)
        .fetch_one(&mut *tx)
        .await?;
        let last: Option<i64> = sqlx::query_scalar(
            "SELECT created_at FROM messages WHERE channel_id = ? ORDER BY seq DESC LIMIT 1",
        )
        .bind(channel.1)
        .fetch_optional(&mut *tx)
        .await?;
        let mut floor = last.unwrap_or(i64::MIN);
        let messages: Vec<_> = messages
            .iter()
            .map(|(message, author)| {
                let message = not_before(message, floor);
                floor = message.created_at;
                (message, *author)
            })
            .collect();
        let placed: Vec<_> = messages
            .iter()
            .enumerate()
            .map(|(n, (message, author))| (next - count + n as i64, message, *author))
            .collect();
        let target = Target {
            key,
            channel: channel.0,
            channel_id: channel.1,
        };
        let read_to = last_live_seq(&mut tx, channel.1).await?;
        let added = insert_messages(&mut tx, &target, &placed).await?;
        count_added(&mut tx, key, channel.0, (&messages, added)).await?;
        still_read(&mut tx, channel.1, (read_to, next - 1)).await?;
        sqlx::query("UPDATE discord_channels SET top = COALESCE(?, top) WHERE snowflake = ?")
            .bind(top.map(to_column))
            .bind(to_column(channel.0))
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        Ok(added)
    }

    /// A message deleted on Discord after it was copied, removed as nobody's doing.
    /// Forwards of it live on there, so the copied ones are cut loose from it first.
    pub(crate) async fn delete_discord_message(
        &self,
        key: &[u8; 32],
        channel: ChannelId,
        id: MessageId,
    ) -> anyhow::Result<MessageDeletion> {
        let forwards: Vec<Uuid> = sqlx::query_scalar(
            "SELECT message_id FROM message_forwards WHERE origin_message_id = ?",
        )
        .bind(id)
        .fetch_all(&self.pool)
        .await?;
        let is_copied = |id: &Uuid| {
            Snowflake::from_uuid(*id).is_some_and(|s| s.is_imported(*id, Kind::Message, key))
        };
        for forward in forwards.into_iter().filter(is_copied) {
            sqlx::query("UPDATE message_forwards SET origin_message_id = ? WHERE message_id = ?")
                .bind(Uuid::nil())
                .bind(forward)
                .execute(&self.pool)
                .await?;
        }
        let number = Snowflake::from_uuid(id.0);
        let of = self.discord_number_of(channel).await?;
        if let (Some(number), Some(of)) = (number, of) {
            self.note_uneven_discord_messages(key, of, &[(number, Uneven::Gone)])
                .await?;
        }
        // Discord keeps the thread; here it waits out of sight for a message to hang off again.
        sqlx::query(
            "UPDATE channels SET parent_message_id = NULL, deleted_at = ?
              WHERE parent_message_id = ? AND deleted_at IS NULL
                AND id IN (SELECT channel_id FROM discord_channels WHERE kind IN (10, 11))",
        )
        .bind(now_ms())
        .bind(id)
        .execute(&self.pool)
        .await?;
        let gone = self.erase_discord_message(channel, id).await?;
        if !gone.deleted {
            // Somebody here deleted it first, and then it must not come back.
            sqlx::query(
                "DELETE FROM discord_count_offsets WHERE channel = ? AND reason = 'gone' AND item = ?
                    AND EXISTS (SELECT 1 FROM message_ops WHERE message_id = ? AND kind = 'delete' AND actor_id IS NOT NULL)",
            )
                .bind(of.map(to_column))
                .bind(number.map(to_column))
                .bind(id)
                .execute(&self.pool)
                .await?;
        }
        Ok(gone)
    }

    /// A copied message removed as nobody's doing, with the forwards of it.
    pub(crate) async fn erase_discord_message(
        &self,
        channel: ChannelId,
        id: MessageId,
    ) -> anyhow::Result<MessageDeletion> {
        let gone = self.delete_message_as(id, None).await?;
        if gone.deleted {
            sqlx::query("UPDATE discord_channels SET copied = copied - 1 WHERE channel_id = ?")
                .bind(channel)
                .execute(&self.pool)
                .await?;
        }
        Ok(gone)
    }

    /// Threads whose first message is gone, or that never had one, still out of sight.
    pub(crate) async fn loose_discord_threads(
        &self,
        parent: Snowflake,
    ) -> anyhow::Result<Vec<Snowflake>> {
        let ids: Vec<i64> = sqlx::query_scalar(
            "SELECT d.snowflake FROM discord_channels d JOIN channels c ON c.id = d.channel_id
              WHERE d.parent = ? AND d.kind IN (10, 11) AND c.parent_message_id IS NULL ORDER BY d.snowflake DESC",
        )
        .bind(to_column(parent))
        .fetch_all(&self.pool)
        .await?;
        Ok(ids.into_iter().map(super::from_column).collect())
    }

    /// The numbers of the messages right before and right after a moment, deleted ones too:
    /// they still hold their place.
    pub(crate) async fn discord_neighbours(
        &self,
        channel: ChannelId,
        at: i64,
    ) -> anyhow::Result<(Option<i64>, Option<i64>)> {
        // One index holds the live ones and another the deleted ones.
        Ok(sqlx::query_as(
            "SELECT (SELECT MAX(seq) FROM (
                         SELECT * FROM (SELECT seq FROM messages WHERE channel_id = ?1 AND created_at <= ?2
                             AND deleted_at IS NULL ORDER BY created_at DESC, seq DESC LIMIT 1)
                         UNION ALL
                         SELECT * FROM (SELECT seq FROM messages WHERE channel_id = ?1 AND created_at <= ?2
                             AND deleted_at IS NOT NULL ORDER BY created_at DESC, seq DESC LIMIT 1))),
                    (SELECT MIN(seq) FROM (
                         SELECT * FROM (SELECT seq FROM messages WHERE channel_id = ?1 AND created_at > ?2
                             AND deleted_at IS NULL ORDER BY created_at, seq LIMIT 1)
                         UNION ALL
                         SELECT * FROM (SELECT seq FROM messages WHERE channel_id = ?1 AND created_at > ?2
                             AND deleted_at IS NOT NULL ORDER BY created_at, seq LIMIT 1)))",
        )
        .bind(channel)
        .bind(at)
        .fetch_one(&self.pool)
        .await?)
    }
}

/// The number of the last message that is still here, 0 without any.
async fn last_live_seq(
    conn: &mut sqlx::SqliteConnection,
    channel: ChannelId,
) -> anyhow::Result<i64> {
    let last: Option<i64> = sqlx::query_scalar(
        "SELECT MAX(seq) FROM messages WHERE channel_id = ? AND deleted_at IS NULL",
    )
    .bind(channel)
    .fetch_one(conn)
    .await?;
    Ok(last.unwrap_or(0))
}

/// Whoever had read to the end still has: what a copy adds is news to nobody.
async fn still_read(
    conn: &mut sqlx::SqliteConnection,
    channel: ChannelId,
    (end, new_end): (i64, i64),
) -> anyhow::Result<()> {
    for sql in [
        "UPDATE read_states SET last_read_seq = ?1 WHERE channel_id = ?2 AND last_read_seq >= ?3",
        "UPDATE copied_history SET read_to = ?1 WHERE channel_id = ?2 AND read_to >= ?3",
    ] {
        sqlx::query(sql)
            .bind(new_end)
            .bind(channel)
            .bind(end)
            .execute(&mut *conn)
            .await?;
    }
    Ok(())
}

/// A line made here for a loose thread has no number on Discord, so it is no copied message.
async fn count_added(
    conn: &mut sqlx::SqliteConnection,
    key: &[u8; 32],
    channel: Snowflake,
    (messages, added): (&[(PlacedMessage, Option<UserId>)], usize),
) -> anyhow::Result<()> {
    if added == 0 {
        return Ok(());
    }
    if messages.iter().all(|(message, _)| message.is_made_up()) {
        let made: Vec<_> = messages
            .iter()
            .filter_map(|(message, _)| Some((message.thread?, Uneven::Made)))
            .collect();
        return write_uneven(conn, key, channel, &made).await;
    }
    sqlx::query("UPDATE discord_channels SET copied = copied + ? WHERE snowflake = ?")
        .bind(added as i64)
        .bind(to_column(channel))
        .execute(conn)
        .await?;
    Ok(())
}
