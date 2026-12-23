// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How much of a channel is here, counted the way Discord counts: a channel together
//! with its threads, for any stretch of time.

use std::collections::HashSet;

use slimm_discord::ids::{Kind, Snowflake};
use sqlx::{QueryBuilder, SqliteConnection};

use super::{from_column, to_column, written_at};
use crate::ids::ChannelId;
use crate::store::Store;

/// Why a message counts on one side only.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Uneven {
    /// A thread's line that points at the message it hangs off.
    Pointer,
    /// Its author asked to be left out.
    LeftOut,
    Unreadable,
    /// Written here so that a thread has something to hang off.
    Made,
    /// Deleted on Discord after it was copied.
    Gone,
    /// A message in another channel here has its id.
    Taken,
}

impl Uneven {
    fn parts(self) -> (&'static str, i64) {
        match self {
            Self::Pointer => ("pointer", 1),
            Self::LeftOut => ("left_out", 1),
            Self::Unreadable => ("unreadable", 1),
            Self::Made => ("made", -1),
            Self::Gone => ("gone", -1),
            Self::Taken => ("taken", 1),
        }
    }
}

/// Remembers messages that one side has and the other does not. One that is here after
/// all, from an earlier copy, already counts.
pub(super) async fn write_uneven(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    channel: Snowflake,
    items: &[(Snowflake, Uneven)],
) -> anyhow::Result<()> {
    for (item, why) in items {
        let (reason, by) = why.parts();
        sqlx::query(
            "INSERT INTO discord_count_offsets (channel, reason, item, at, by)
             SELECT ?1, ?2, ?3, ?4, ?5
              WHERE ?5 < 0 OR NOT EXISTS (SELECT 1 FROM messages WHERE id = ?6 AND channel_id =
                        (SELECT channel_id FROM discord_channels WHERE snowflake = ?1))
             ON CONFLICT DO NOTHING",
        )
        .bind(to_column(channel))
        .bind(reason)
        .bind(to_column(*item))
        .bind(written_at(*item))
        .bind(by)
        .bind(item.imported_uuid(Kind::Message, key))
        .execute(&mut *conn)
        .await?;
    }
    Ok(())
}

impl Store {
    pub(crate) async fn note_uneven_discord_messages(
        &self,
        key: &[u8; 32],
        channel: Snowflake,
        items: &[(Snowflake, Uneven)],
    ) -> anyhow::Result<()> {
        if items.is_empty() {
            return Ok(());
        }
        let mut tx = self.begin_write().await?;
        write_uneven(&mut tx, key, channel, items).await?;
        tx.commit().await?;
        Ok(())
    }

    /// Which of these a copy deleted because Discord did not show them.
    pub(crate) async fn discord_messages_taken_for_gone(
        &self,
        channel: Snowflake,
        messages: &[Snowflake],
    ) -> anyhow::Result<HashSet<Snowflake>> {
        if messages.is_empty() {
            return Ok(HashSet::new());
        }
        let mut query = QueryBuilder::new(
            "SELECT item FROM discord_count_offsets WHERE reason = 'gone' AND channel = ",
        );
        query.push_bind(to_column(channel)).push(" AND item IN (");
        let mut list = query.separated(", ");
        for message in messages {
            list.push_bind(to_column(*message));
        }
        query.push(")");
        let found: Vec<i64> = query.build_query_scalar().fetch_all(&self.pool).await?;
        Ok(found.into_iter().map(from_column).collect())
    }

    /// How many of these were passed over because a message elsewhere has their id.
    pub(crate) async fn discord_ids_taken(
        &self,
        channel: Snowflake,
        messages: impl Iterator<Item = Snowflake>,
    ) -> anyhow::Result<usize> {
        let mut query = QueryBuilder::new(
            "SELECT COUNT(*) FROM discord_count_offsets WHERE reason = 'taken' AND channel = ",
        );
        query.push_bind(to_column(channel)).push(" AND item IN (");
        let mut list = query.separated(", ");
        for message in messages {
            list.push_bind(to_column(message));
        }
        query.push(")");
        let count: i64 = query.build_query_scalar().fetch_one(&self.pool).await?;
        Ok(count as usize)
    }

    /// Every channel of a server with messages whose id is taken: its name, how many, and some of them.
    pub(crate) async fn discord_channels_with_taken_ids(
        &self,
        guild: i64,
    ) -> anyhow::Result<Vec<(String, i64, String)>> {
        Ok(sqlx::query_as(
            "SELECT d.name, COUNT(*), group_concat(o.item, ', ') FILTER (WHERE o.nth <= 10)
               FROM (SELECT channel, item, ROW_NUMBER() OVER (PARTITION BY channel ORDER BY item) AS nth
                       FROM discord_count_offsets WHERE reason = 'taken') o
               JOIN discord_channels d ON d.snowflake = o.channel
              WHERE d.guild_id = ? GROUP BY d.snowflake ORDER BY d.snowflake",
        )
        .bind(guild)
        .fetch_all(&self.pool)
        .await?)
    }

    /// What Discord should count for a channel and its threads from one moment until another.
    pub(crate) async fn count_discord_family(
        &self,
        head: Snowflake,
        (from, until): (i64, i64),
    ) -> anyhow::Result<i64> {
        Ok(sqlx::query_scalar(
            "SELECT COALESCE(SUM(
                 (SELECT COUNT(*) FROM messages m WHERE m.channel_id = d.channel_id
                     AND m.deleted_at IS NULL AND m.created_at >= ?2 AND m.created_at < ?3)
               + (SELECT COUNT(*) FROM messages m WHERE m.channel_id = d.channel_id
                     AND m.deleted_at IS NOT NULL AND m.created_at >= ?2 AND m.created_at < ?3)
               + (SELECT COALESCE(SUM(o.by), 0) FROM discord_count_offsets o
                   WHERE o.channel = d.snowflake AND o.at >= ?2 AND o.at < ?3)), 0)
               FROM discord_channels d WHERE d.snowflake = ?1 OR d.parent = ?1",
        )
        .bind(to_column(head))
        .bind(from)
        .bind(until)
        .fetch_one(&self.pool)
        .await?)
    }

    /// When a channel was first seen: everything Discord held then belongs to the walk.
    pub(crate) async fn discord_channel_seen_at(&self, id: Snowflake) -> anyhow::Result<i64> {
        Ok(
            sqlx::query_scalar("SELECT seen_at FROM discord_channels WHERE snowflake = ?")
                .bind(to_column(id))
                .fetch_optional(&self.pool)
                .await?
                .unwrap_or(0),
        )
    }

    /// When the oldest of a channel's last `count` messages was written.
    pub(crate) async fn time_of_last_messages(
        &self,
        channel: ChannelId,
        count: i64,
    ) -> anyhow::Result<Option<i64>> {
        Ok(sqlx::query_scalar(
            "SELECT MIN(created_at) FROM (SELECT created_at FROM messages
              WHERE channel_id = ? AND deleted_at IS NULL ORDER BY seq DESC LIMIT ?)",
        )
        .bind(channel)
        .bind(count)
        .fetch_one(&self.pool)
        .await?)
    }

    /// The number of the first copied message from this moment on.
    pub(crate) async fn first_discord_seq_from(
        &self,
        channel: ChannelId,
        at: i64,
    ) -> anyhow::Result<Option<i64>> {
        Ok(sqlx::query_scalar(
            "SELECT seq FROM messages WHERE channel_id = ? AND created_at >= ? AND deleted_at IS NULL
              ORDER BY created_at, seq LIMIT 1",
        )
        .bind(channel)
        .bind(at)
        .fetch_optional(&self.pool)
        .await?)
    }

    /// Whose number on Discord a channel here has.
    pub(super) async fn discord_number_of(
        &self,
        channel: ChannelId,
    ) -> anyhow::Result<Option<Snowflake>> {
        let id: Option<i64> =
            sqlx::query_scalar("SELECT snowflake FROM discord_channels WHERE channel_id = ?")
                .bind(channel)
                .fetch_optional(&self.pool)
                .await?;
        Ok(id.map(from_column))
    }
}
