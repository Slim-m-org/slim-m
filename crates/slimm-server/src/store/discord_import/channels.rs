// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where the walk through each channel and thread stands.

use sqlx::Row;

use super::jobs::words;
use super::{FIRST_LIVE_SEQ, SEQ_STEP, from_column, to_column};
use crate::ids::ChannelId;
use crate::store::Store;
use slimm_discord::ids::Snowflake;

words!(ChannelState {
    Waiting = "waiting",
    Reading = "reading",
    Checking = "checking",
    Done = "done",
    NoAccess = "no_access",
    Gone = "gone",
    Skipped = "skipped"
});

#[derive(Debug, Clone)]
pub(crate) struct ChannelRow {
    pub snowflake: Snowflake,
    pub channel_id: Option<ChannelId>,
    pub parent: Option<Snowflake>,
    pub kind: i64,
    pub name: String,
    pub state: ChannelState,
    pub expected: i64,
    pub top: Option<Snowflake>,
    pub before: Option<Snowflake>,
    pub copied: i64,
    /// When it had been deleted here before a later copy brought it back.
    pub revived_at: Option<i64>,
}

impl ChannelRow {
    pub(crate) fn is_thread(&self) -> bool {
        matches!(self.kind, 10..=12)
    }

    pub(crate) fn is_forum(&self) -> bool {
        matches!(self.kind, 15 | 16)
    }
}

/// Counts over every channel of a server.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub(crate) struct Totals {
    pub channels: i64,
    pub channels_done: i64,
    pub expected: i64,
    pub copied: i64,
    pub files_open: i64,
    pub files_failed: i64,
}

const COLUMNS: &str =
    "snowflake, channel_id, parent, kind, name, state, expected, top, before, copied, revived_at";

fn channel_of(row: &sqlx::sqlite::SqliteRow) -> anyhow::Result<ChannelRow> {
    let id = |name: &str| -> anyhow::Result<Option<Snowflake>> {
        Ok(row.try_get::<Option<i64>, _>(name)?.map(from_column))
    };
    Ok(ChannelRow {
        snowflake: from_column(row.try_get("snowflake")?),
        channel_id: row.try_get("channel_id")?,
        parent: id("parent")?,
        kind: row.try_get("kind")?,
        name: row.try_get("name")?,
        state: ChannelState::parse(row.try_get("state")?)?,
        expected: row.try_get("expected")?,
        top: id("top")?,
        before: id("before")?,
        copied: row.try_get("copied")?,
        revived_at: row.try_get("revived_at")?,
    })
}

impl Store {
    /// Remembers channels that were listed at `seen_at`; one that is known keeps its place in the walk.
    pub(crate) async fn save_discord_channels(
        &self,
        (guild, seen_at): (i64, i64),
        channels: &[(ChannelRow, String)],
    ) -> anyhow::Result<()> {
        for part in channels.chunks(500) {
            self.save_some_channels((guild, seen_at), part).await?;
        }
        Ok(())
    }

    async fn save_some_channels(
        &self,
        (guild, seen_at): (i64, i64),
        channels: &[(ChannelRow, String)],
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        for (channel, raw) in channels {
            sqlx::query(
                "INSERT INTO discord_channels
                     (snowflake, guild_id, channel_id, parent, kind, name, state, expected, top, next_seq, raw, seen_at, rules)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12,
                         COALESCE(json_extract(?11, '$.permission_overwrites'), '[]'))
                 ON CONFLICT (snowflake) DO UPDATE SET
                     channel_id = COALESCE(discord_channels.channel_id, excluded.channel_id),
                     name = excluded.name, raw = excluded.raw,
                     expected = MAX(discord_channels.expected, excluded.expected),
                     state = CASE WHEN discord_channels.state IN ('no_access', 'gone', 'skipped')
                                  THEN excluded.state ELSE discord_channels.state END",
            )
            .bind(to_column(channel.snowflake))
            .bind(guild)
            .bind(channel.channel_id)
            .bind(channel.parent.map(to_column))
            .bind(channel.kind)
            .bind(&channel.name)
            .bind(channel.state.as_str())
            .bind(channel.expected)
            .bind(channel.top.map(to_column))
            .bind(FIRST_LIVE_SEQ - SEQ_STEP)
            .bind(raw)
            .bind(seen_at)
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await?;
        Ok(())
    }

    pub(crate) async fn discord_channels(&self, guild: i64) -> anyhow::Result<Vec<ChannelRow>> {
        let sql = format!(
            "SELECT {COLUMNS} FROM discord_channels WHERE guild_id = ? ORDER BY expected DESC, snowflake"
        );
        let rows = sqlx::query(sqlx::AssertSqlSafe(sql))
            .bind(guild)
            .fetch_all(&self.pool)
            .await?;
        rows.iter().map(channel_of).collect()
    }

    /// A channel with its threads, the channel first.
    pub(crate) async fn discord_family(&self, head: Snowflake) -> anyhow::Result<Vec<ChannelRow>> {
        let sql = format!(
            "SELECT {COLUMNS} FROM discord_channels WHERE snowflake = ?1 OR parent = ?1
              ORDER BY snowflake != ?1, snowflake"
        );
        let rows = sqlx::query(sqlx::AssertSqlSafe(sql))
            .bind(to_column(head))
            .fetch_all(&self.pool)
            .await?;
        rows.iter().map(channel_of).collect()
    }

    /// What Discord sent for a channel, for the parts slim-m has no column for.
    pub(crate) async fn discord_channel_raw(
        &self,
        id: Snowflake,
    ) -> anyhow::Result<Option<serde_json::Value>> {
        let raw: Option<String> =
            sqlx::query_scalar("SELECT raw FROM discord_channels WHERE snowflake = ?")
                .bind(to_column(id))
                .fetch_optional(&self.pool)
                .await?;
        Ok(raw.map(|raw| serde_json::from_str(&raw)).transpose()?)
    }

    pub(crate) async fn set_discord_channel_state(
        &self,
        id: Snowflake,
        state: ChannelState,
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_channels SET state = ? WHERE snowflake = ?")
            .bind(state.as_str())
            .bind(to_column(id))
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    /// Calls a channel and its threads done once they are checked.
    pub(crate) async fn finish_discord_family(&self, head: Snowflake) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_channels SET state = 'done', revived_at = NULL
              WHERE (snowflake = ?1 OR parent = ?1) AND state = 'checking'",
        )
        .bind(to_column(head))
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    pub(crate) async fn expect_in_discord_channel(
        &self,
        id: Snowflake,
        expected: i64,
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_channels SET expected = ? WHERE snowflake = ?")
            .bind(expected)
            .bind(to_column(id))
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    pub(crate) async fn discord_import_totals(&self, guild: i64) -> anyhow::Result<Totals> {
        let (channels, channels_done, expected, copied): (i64, i64, i64, i64) = sqlx::query_as(
            "SELECT COUNT(*), COALESCE(SUM(state NOT IN ('waiting', 'reading', 'checking')), 0),
                    COALESCE(SUM(MAX(expected, copied)), 0), COALESCE(SUM(copied), 0)
               FROM discord_channels WHERE guild_id = ? AND kind != 4 AND state != 'skipped'",
        )
        .bind(guild)
        .fetch_one(&self.pool)
        .await?;
        let (files_open, files_failed): (i64, i64) = sqlx::query_as(
            "SELECT (SELECT COUNT(*) FROM discord_import_files WHERE problem IS NULL),
                    (SELECT COUNT(*) FROM discord_import_files WHERE problem IS NOT NULL)",
        )
        .fetch_one(&self.pool)
        .await?;
        Ok(Totals {
            channels,
            channels_done,
            expected,
            copied,
            files_open,
            files_failed,
        })
    }

    /// Messages left in the channel that will take longest: one channel cannot be read faster by asking twice.
    pub(crate) async fn largest_open_discord_channel(&self, guild: i64) -> anyhow::Result<i64> {
        let left: Option<i64> = sqlx::query_scalar(
            "SELECT MAX(expected - copied) FROM discord_channels
              WHERE guild_id = ? AND state IN ('waiting', 'reading')",
        )
        .bind(guild)
        .fetch_one(&self.pool)
        .await?;
        Ok(left.unwrap_or(0).max(0))
    }

    /// How many messages keep which part beside them; the text as sent is there as well and no loss.
    pub(crate) async fn count_imported_extras(&self) -> anyhow::Result<Vec<(String, i64)>> {
        Ok(sqlx::query_as(
            "SELECT part.key, COUNT(*) FROM imported_message_extras, json_each(body) part
              WHERE part.key NOT IN ('text', 'reply_to') GROUP BY part.key ORDER BY 2 DESC",
        )
        .fetch_all(&self.pool)
        .await?)
    }

    /// What a new copy tries again: channels an earlier one could not read, and with `all` a
    /// second look at those it finished.
    pub(crate) async fn reopen_discord_channels(&self, all: bool) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_channels
                SET state = CASE WHEN state = 'done' THEN 'checking' WHEN before IS NULL THEN 'waiting' ELSE 'reading' END
              WHERE state = 'no_access' OR (?1 AND state = 'done' AND channel_id IS NOT NULL)",
        )
        .bind(all)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    pub(crate) async fn count_imported_people(&self) -> anyhow::Result<i64> {
        Ok(sqlx::query_scalar("SELECT COUNT(*) FROM imported_people")
            .fetch_one(&self.pool)
            .await?)
    }
}
