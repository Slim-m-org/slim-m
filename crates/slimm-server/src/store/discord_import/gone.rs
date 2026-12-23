// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Copied channels that Discord has nothing of any more. Whether their messages go here as well
//! is for an administrator to say, and what they said is kept for the next copy.

use slimm_discord::ids::{Kind, Snowflake};
use uuid::Uuid;

use super::{from_column, to_column};
use crate::ids::{ChannelId, MessageId};
use crate::store::{Store, now_ms};

/// Messages looked at in one step of a deletion.
const AT_ONCE: i64 = 200;

/// A question that waits for an administrator, or is being carried out.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Gone {
    /// The channel or thread here.
    pub channel: ChannelId,
    pub name: String,
    /// Deleted on Discord, and not only empty.
    pub is_deleted: bool,
    /// How many of its messages were here when it was asked.
    pub messages: i64,
    /// An administrator said yes, and it goes on.
    pub is_going: bool,
}

/// What an administrator wants deleted.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Going {
    pub channel: Snowflake,
    pub is_deleted: bool,
    pub up_to: i64,
}

impl Store {
    /// Discord shows nothing where so many messages are here.
    pub(crate) async fn ask_about_emptied(
        &self,
        guild: i64,
        channel: Snowflake,
        messages: i64,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO discord_gone (channel, guild_id, is_deleted, messages, up_to) VALUES (?, ?, 0, ?, ?)
             ON CONFLICT DO UPDATE SET messages = excluded.messages, up_to = excluded.up_to, state = 'open'
                    WHERE discord_gone.state != 'deleting'",
        )
        .bind(to_column(channel))
        .bind(guild)
        .bind(messages)
        .bind(now_ms())
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    /// Asks about every channel that Discord has deleted and that is still here. One that went
    /// with its threads is one question.
    pub(crate) async fn ask_about_deleted(&self, guild: i64) -> anyhow::Result<Vec<String>> {
        let deleted: Vec<(i64, String, i64)> = sqlx::query_as(
            "SELECT d.snowflake, d.name,
                    d.copied + (SELECT COALESCE(SUM(t.copied), 0) FROM discord_channels t
                                 WHERE t.parent = d.snowflake AND t.kind IN (10, 11, 12))
               FROM discord_channels d JOIN channels c ON c.id = d.channel_id
              WHERE d.guild_id = ?1 AND d.state = 'gone' AND d.kind != 4 AND c.deleted_at IS NULL
                AND NOT (d.kind IN (10, 11, 12) AND EXISTS
                    (SELECT 1 FROM discord_channels h WHERE h.snowflake = d.parent AND h.state = 'gone'))",
        )
        .bind(guild)
        .fetch_all(&self.pool)
        .await?;
        let mut asked = Vec::new();
        for (channel, name, messages) in deleted {
            let new = sqlx::query(
                "INSERT INTO discord_gone (channel, guild_id, is_deleted, messages, up_to) VALUES (?, ?, 1, ?, ?)
                 ON CONFLICT DO UPDATE SET is_deleted = 1, messages = excluded.messages,
                        up_to = excluded.up_to, state = 'open'
                        WHERE discord_gone.is_deleted = 0",
            )
            .bind(channel)
            .bind(guild)
            .bind(messages)
            .bind(now_ms())
            .execute(&self.pool)
            .await?;
            if new.rows_affected() == 1 {
                asked.push(name);
            }
        }
        Ok(asked)
    }

    /// What Discord shows again is no question any more. An answer that was given stays.
    pub(crate) async fn is_not_gone(&self, channel: Snowflake) -> anyhow::Result<()> {
        sqlx::query("DELETE FROM discord_gone WHERE channel = ? AND state = 'open'")
            .bind(to_column(channel))
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    /// Up to when an administrator said that a channel's messages stay.
    pub(crate) async fn kept_up_to(&self, channel: Snowflake) -> anyhow::Result<Option<i64>> {
        Ok(sqlx::query_scalar(
            "SELECT up_to FROM discord_gone WHERE channel = ? AND state = 'kept'",
        )
        .bind(to_column(channel))
        .fetch_optional(&self.pool)
        .await?)
    }

    /// Everything that waits for an answer or is being deleted, the largest first.
    pub(crate) async fn discord_gone(&self) -> anyhow::Result<Vec<Gone>> {
        let rows: Vec<(ChannelId, String, bool, i64, bool)> = sqlx::query_as(
            "SELECT d.channel_id, d.name, g.is_deleted != 0, g.messages, g.state = 'deleting'
               FROM discord_gone g JOIN discord_channels d ON d.snowflake = g.channel
              WHERE g.state IN ('open', 'deleting') AND d.channel_id IS NOT NULL
              ORDER BY g.messages DESC, g.channel",
        )
        .fetch_all(&self.pool)
        .await?;
        let rows = rows.into_iter();
        Ok(rows
            .map(|(channel, name, is_deleted, messages, is_going)| Gone {
                channel,
                name,
                is_deleted,
                messages,
                is_going,
            })
            .collect())
    }

    /// Writes an administrator's answer down. False when nobody asked about this channel.
    pub(crate) async fn answer_gone(
        &self,
        channel: ChannelId,
        delete: bool,
    ) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE discord_gone SET state = ? WHERE state = 'open'
                AND channel = (SELECT snowflake FROM discord_channels WHERE channel_id = ?)",
        )
        .bind(if delete { "deleting" } else { "kept" })
        .bind(channel)
        .execute(&self.pool)
        .await?;
        Ok(done.rows_affected() == 1)
    }

    pub(crate) async fn next_going(&self) -> anyhow::Result<Option<Going>> {
        let row: Option<(i64, bool, i64)> = sqlx::query_as(
            "SELECT channel, is_deleted != 0, up_to FROM discord_gone WHERE state = 'deleting' LIMIT 1",
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|(channel, is_deleted, up_to)| Going {
            channel: from_column(channel),
            is_deleted,
            up_to,
        }))
    }

    pub(crate) async fn end_going(&self, channel: Snowflake) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_gone SET state = 'deleted' WHERE channel = ? AND state = 'deleting'",
        )
        .bind(to_column(channel))
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    /// Copied messages of a channel from before `up_to`, after the number `after`, and the last
    /// number looked at; none when that was the end.
    pub(crate) async fn some_copied_messages(
        &self,
        key: &[u8; 32],
        (channel, up_to): (ChannelId, i64),
        after: i64,
    ) -> anyhow::Result<Option<(i64, Vec<MessageId>)>> {
        let rows: Vec<(i64, Uuid)> = sqlx::query_as(
            "SELECT seq, id FROM messages WHERE channel_id = ? AND deleted_at IS NULL AND seq > ?
              ORDER BY seq LIMIT ?",
        )
        .bind(channel)
        .bind(after)
        .bind(AT_ONCE)
        .fetch_all(&self.pool)
        .await?;
        let Some((last, _)) = rows.last() else {
            return Ok(None);
        };
        let last = *last;
        let is_meant = |id: &Uuid| {
            Snowflake::from_uuid(*id).is_some_and(|number| {
                number.is_imported(*id, Kind::Message, key) && number.unix_ms() as i64 <= up_to
            })
        };
        let found = rows.into_iter().map(|(_, id)| id).filter(is_meant);
        Ok(Some((last, found.map(MessageId).collect())))
    }
}
