// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a later copy finds: channels that were deleted here and come back, threads that
//! still have no message, and rules that changed on Discord.

use std::collections::HashMap;

use slimm_discord::ids::Snowflake;
use slimm_discord::reach::Readers;
use uuid::Uuid;

use super::blocks::{LeftOut, blocked_among};
use super::pages::{PlacedMessage, Target, attach_thread, link_replies};
use super::parts::insert_parts;
use super::{forwards, from_column, to_column};
use crate::ids::{ChannelId, UserId};
use crate::store::{Store, now_ms};

/// Everything of a message that comes from Discord alone and outlives its deletion.
const KEPT_PARTS: [&str; 5] = [
    "imported_message_extras",
    "imported_reactions",
    "message_link_preview_suppressions",
    "message_forwards",
    "discord_import_files",
];

impl Store {
    /// Whether something of its server was here before this copy began.
    pub(crate) async fn is_later_discord_copy(&self, import: Uuid) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM discord_imports i JOIN discord_channels c ON c.guild_id = i.guild_id
                             WHERE i.id = ? AND c.seen_at < i.created_at)",
        )
        .bind(import)
        .fetch_one(&self.pool)
        .await?)
    }

    /// Messages that went with their channel come back in their old places.
    pub(crate) async fn restore_discord_messages(
        &self,
        key: &[u8; 32],
        (channel, channel_id): (Snowflake, ChannelId),
        messages: &[(PlacedMessage, Option<UserId>)],
    ) -> anyhow::Result<usize> {
        let mut tx = self.begin_write().await?;
        let authors = messages.iter().filter_map(|(message, _)| message.author);
        let blocked = blocked_among(&mut tx, key, authors).await?;
        let left_out = LeftOut::read(&mut tx, key).await?;
        let mut back = Vec::new();
        let mut taken_for_gone = 0;
        for (message, author) in messages {
            if message
                .author
                .is_some_and(|author| blocked.contains(&author))
            {
                continue;
            }
            let message = left_out.out_of_message(message)?;
            let done = sqlx::query(
                "UPDATE messages SET deleted_at = NULL, content = ?, edited_at = ?, author_id = COALESCE(?, author_id)
                  WHERE id = ? AND channel_id = ? AND deleted_at IS NOT NULL",
            )
            .bind(&message.content)
            .bind(message.edited_at)
            .bind(author)
            .bind(message.id)
            .bind(channel_id)
            .execute(&mut *tx)
            .await?;
            if done.rows_affected() == 0 {
                continue;
            }
            let counted = sqlx::query(
                "DELETE FROM discord_count_offsets WHERE channel = ? AND reason = 'gone' AND item = ?",
            )
            .bind(to_column(channel))
            .bind(to_column(message.snowflake))
            .execute(&mut *tx)
            .await?;
            taken_for_gone += counted.rows_affected() as i64;
            for table in KEPT_PARTS {
                let sql = format!("DELETE FROM {table} WHERE message_id = ?");
                sqlx::query(sqlx::AssertSqlSafe(sql))
                    .bind(message.id)
                    .execute(&mut *tx)
                    .await?;
            }
            // A poll keeps the votes of members, so the one that is here stays.
            let has_poll: bool =
                sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM polls WHERE message_id = ?)")
                    .bind(message.id)
                    .fetch_one(&mut *tx)
                    .await?;
            let poll = message.poll.clone().filter(|_| !has_poll);
            let votes = message.poll.iter().filter(|_| has_poll);
            for (n, (_, votes)) in votes.flat_map(|poll| poll.options.iter().enumerate()) {
                sqlx::query(
                    "INSERT INTO imported_poll_votes (message_id, position, count)
                     SELECT message_id, position, ?3 FROM poll_options
                      WHERE message_id = ?1 AND position = ?2 AND ?3 > 0 ON CONFLICT DO NOTHING",
                )
                .bind(message.id)
                .bind(n as i64)
                .bind(*votes)
                .execute(&mut *tx)
                .await?;
            }
            let id = crate::ids::MessageId(message.id);
            back.push(PlacedMessage {
                poll,
                ..message.into_owned()
            });
            crate::store::message_ops::insert_message_op(
                &mut tx,
                channel_id,
                id,
                "edit",
                None,
                now_ms(),
            )
            .await?;
        }
        if back.is_empty() {
            tx.commit().await?;
            return Ok(0);
        }
        sqlx::query("UPDATE discord_channels SET copied = copied + ? WHERE snowflake = ?")
            .bind(taken_for_gone)
            .bind(to_column(channel))
            .execute(&mut *tx)
            .await?;
        let target = Target {
            key,
            channel,
            channel_id,
        };
        let back: Vec<&PlacedMessage> = back.iter().collect();
        insert_parts(&mut tx, &target, &back).await?;
        link_replies(&mut tx, &target, &back).await?;
        forwards::link(&mut tx, &back).await?;
        tx.commit().await?;
        // A copied poll may still be open.
        self.alarms.poll_end.ring();
        Ok(back.len())
    }

    /// Hangs a thread off the message it was opened on, when that is here.
    pub(crate) async fn attach_discord_thread(
        &self,
        parent: ChannelId,
        thread: Snowflake,
        message: Uuid,
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let is_here: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM messages WHERE id = ? AND channel_id = ? AND deleted_at IS NULL)",
        )
        .bind(message)
        .bind(parent)
        .fetch_one(&mut *tx)
        .await?;
        let done = is_here && attach_thread(&mut tx, thread, message).await?;
        tx.commit().await?;
        Ok(done)
    }

    /// Channels with threads nobody sees yet, and how many of them each has.
    pub(crate) async fn discord_channels_with_hidden_threads(
        &self,
        guild: i64,
    ) -> anyhow::Result<Vec<(Snowflake, i64)>> {
        let rows: Vec<(i64, i64)> = sqlx::query_as(
            "SELECT d.parent, COUNT(*) FROM discord_channels d JOIN channels c ON c.id = d.channel_id
              WHERE d.guild_id = ? AND d.kind IN (10, 11) AND d.parent IS NOT NULL
                AND c.parent_message_id IS NULL GROUP BY d.parent",
        )
        .bind(guild)
        .fetch_all(&self.pool)
        .await?;
        let rows = rows.into_iter();
        Ok(rows
            .map(|(parent, count)| (from_column(parent), count))
            .collect())
    }

    /// Who read every channel on Discord when it was made here.
    pub(crate) async fn discord_readers_when_placed(
        &self,
        guild: i64,
    ) -> anyhow::Result<HashMap<Snowflake, (ChannelId, Readers)>> {
        let rows: Vec<(i64, ChannelId, String)> = sqlx::query_as(
            "SELECT snowflake, channel_id, readers FROM discord_channels
              WHERE guild_id = ? AND channel_id IS NOT NULL AND kind NOT IN (4, 10, 11, 12)",
        )
        .bind(guild)
        .fetch_all(&self.pool)
        .await?;
        rows.into_iter()
            .map(|(id, channel, readers)| {
                Ok((from_column(id), (channel, serde_json::from_str(&readers)?)))
            })
            .collect()
    }
}
