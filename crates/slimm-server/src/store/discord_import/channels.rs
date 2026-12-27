// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where the walk through each channel and thread stands.

use futures_util::TryStreamExt;
use sqlx::{Row, SqliteConnection};

use super::blocks::LeftOut;
use super::states::words;
use super::{FIRST_LIVE_SEQ, SEQ_STEP, from_column, to_column};
use crate::ids::ChannelId;
use crate::store::Store;
use slimm_discord::ids::Snowflake;
use slimm_discord::reach::Readers;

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
    /// Emptied here because Discord showed nothing, which a reading has to confirm.
    pub given_up: bool,
    /// Finished by an earlier copy; this one looks for what was deleted or edited since.
    pub reopened: bool,
}

/// A channel as Discord listed it, and who reads it there.
#[derive(Debug, Clone)]
pub(crate) struct ListedChannel {
    pub row: ChannelRow,
    pub raw: String,
    pub readers: Readers,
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
    /// Messages that are read a second time, and how many were so far.
    pub to_check: i64,
    pub checked: i64,
    pub files_open: i64,
    pub files_failed: i64,
}

const COLUMNS: &str = "snowflake, channel_id, parent, kind, name, state, expected, top, before, copied, revived_at, reopened, given_up";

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
        given_up: row.try_get("given_up")?,
        reopened: row.try_get("reopened")?,
    })
}

impl Store {
    /// Remembers channels that were listed at `seen_at`; one that is known keeps its place in the walk.
    pub(crate) async fn save_discord_channels(
        &self,
        (guild, seen_at): (i64, i64),
        channels: &[ListedChannel],
    ) -> anyhow::Result<()> {
        for part in channels.chunks(500) {
            self.save_some_channels((guild, seen_at), part).await?;
        }
        Ok(())
    }

    async fn save_some_channels(
        &self,
        (guild, seen_at): (i64, i64),
        channels: &[ListedChannel],
    ) -> anyhow::Result<()> {
        let key = self.discord_key().await?;
        let mut tx = self.begin_write().await?;
        // Asked where it is written: whoever was removed before this is not brought back by it.
        let left_out = LeftOut::read(&mut tx, &key).await?;
        for listed in channels {
            let channel = &listed.row;
            sqlx::query(
                "INSERT INTO discord_channels
                     (snowflake, guild_id, channel_id, parent, kind, name, state, expected, top, next_seq, raw, seen_at, readers)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)
                 ON CONFLICT (snowflake) DO UPDATE SET
                     readers = CASE WHEN discord_channels.channel_id IS NULL THEN excluded.readers ELSE discord_channels.readers END,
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
            .bind(left_out.out_of(&listed.raw))
            .bind(seen_at)
            .bind(serde_json::to_string(&listed.readers)?)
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
        let rows = sqlx::query(sqlx::AssertSqlSafe(sql)).bind(guild);
        // Row by row: a hundred thousand threads as raw rows take far more than what is kept.
        let rows = rows.fetch(&self.pool).map_err(anyhow::Error::from);
        rows.and_then(async |row| channel_of(&row))
            .try_collect()
            .await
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
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Calls a channel and its threads done once they are checked.
    pub(crate) async fn finish_discord_family(&self, head: Snowflake) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        sqlx::query(
            "DELETE FROM discord_second_looks
              WHERE channel IN (SELECT snowflake FROM discord_channels WHERE snowflake = ?1 OR parent = ?1)",
        )
        .bind(to_column(head))
        .execute(&mut *tx)
        .await?;
        sqlx::query(
            "UPDATE discord_channels SET state = 'done', revived_at = NULL, reopened = 0
              WHERE (snowflake = ?1 OR parent = ?1) AND state = 'checking'",
        )
        .bind(to_column(head))
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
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
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// `at_most` is how much of a finished channel this copy reads again.
    pub(crate) async fn discord_import_totals(
        &self,
        guild: i64,
        at_most: i64,
    ) -> anyhow::Result<Totals> {
        let counted: (i64, i64, i64, i64, i64, i64) = sqlx::query_as(
            "SELECT COUNT(*), COALESCE(SUM(state NOT IN ('waiting', 'reading', 'checking')), 0),
                    COALESCE(SUM(MAX(expected, copied)), 0), COALESCE(SUM(copied), 0),
                    COALESCE(SUM(MAX(again, CASE WHEN reopened AND state = 'checking' THEN MIN(copied, ?2) ELSE 0 END)), 0),
                    COALESCE(SUM(again), 0)
               FROM discord_channels WHERE guild_id = ?1 AND kind != 4 AND state != 'skipped'",
        )
        .bind(guild)
        .bind(at_most)
        .fetch_one(&self.pool)
        .await?;
        let (channels, channels_done, expected, copied, to_check, checked) = counted;
        let (files_open, files_failed): (i64, i64) = sqlx::query_as(
            "SELECT (SELECT COUNT(*) FROM discord_import_files WHERE problem IS NULL),
                    (SELECT COUNT(*) FROM discord_import_files WHERE problem IS NOT NULL AND problem != 'left out')",
        )
        .fetch_one(&self.pool)
        .await?;
        Ok(Totals {
            channels,
            channels_done,
            expected,
            copied,
            to_check,
            checked,
            files_open,
            files_failed,
        })
    }

    /// Messages left in the channel that will take longest: one channel cannot be read faster by asking twice.
    pub(crate) async fn largest_open_discord_channel(
        &self,
        guild: i64,
        at_most: i64,
    ) -> anyhow::Result<i64> {
        let left: Option<i64> = sqlx::query_scalar(
            "SELECT MAX(CASE WHEN state = 'checking' THEN MIN(copied, ?2) - again ELSE expected - copied END)
               FROM discord_channels
              WHERE guild_id = ?1 AND (state IN ('waiting', 'reading') OR (state = 'checking' AND reopened))",
        )
        .bind(guild)
        .bind(at_most)
        .fetch_one(&self.pool)
        .await?;
        Ok(left.unwrap_or(0).max(0))
    }

    /// Whether a copy that runs or rests has not reached the first message of this channel yet.
    pub(crate) async fn is_history_being_copied(&self, channel: ChannelId) -> anyhow::Result<bool> {
        let known = "SELECT EXISTS (SELECT 1 FROM discord_channels d JOIN discord_imports i ON i.guild_id = d.guild_id
                WHERE d.channel_id = ? AND d.state IN ('waiting', 'reading') AND i.state IN ('running', 'paused'))";
        Ok(sqlx::query_scalar(known)
            .bind(channel)
            .fetch_one(&self.pool)
            .await?)
    }

    /// Messages of a server that show the time of the one above them, because theirs would be out of order.
    pub(crate) async fn count_moved_discord_times(&self, guild: i64) -> anyhow::Result<i64> {
        Ok(sqlx::query_scalar(
            "SELECT COUNT(*) FROM imported_message_extras e CROSS JOIN messages m ON m.id = e.message_id
              WHERE e.body ->> ?1 IS NOT NULL AND EXISTS
                    (SELECT 1 FROM discord_channels c WHERE c.channel_id = m.channel_id AND c.guild_id = ?2)",
        )
        .bind(super::SAID_AT)
        .bind(guild)
        .fetch_one(&self.pool)
        .await?)
    }

    /// Channels that were opened again and then passed over are as finished as before.
    pub(crate) async fn close_passed_over_channels(&self, guild: i64) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_channels SET state = 'done', reopened = 0
              WHERE guild_id = ? AND state = 'checking' AND reopened = 1",
        )
        .bind(guild)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Everything Discord had at `seen_at` is here now, for these channels.
    pub(crate) async fn discord_channels_are_complete(
        &self,
        seen_at: i64,
        channels: &[Snowflake],
    ) -> anyhow::Result<()> {
        let channels: Vec<i64> = channels.iter().map(|id| to_column(*id)).collect();
        sqlx::query(
            "UPDATE discord_channels SET seen_at = MAX(seen_at, ?)
              WHERE snowflake IN (SELECT value FROM json_each(?))",
        )
        .bind(seen_at)
        .bind(serde_json::to_string(&channels)?)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    pub(crate) async fn count_imported_people(&self, guild: i64) -> anyhow::Result<i64> {
        let sql = "SELECT COUNT(*) FROM imported_people p
                    WHERE EXISTS (SELECT 1 FROM json_each(p.guilds) WHERE value = ?)";
        Ok(sqlx::query_scalar(sql)
            .bind(guild)
            .fetch_one(&self.pool)
            .await?)
    }
}

/// What a new copy looks at again: channels an earlier one could not read, and unless
/// nothing is to be checked also those it finished.
pub(super) async fn reopen(
    conn: &mut SqliteConnection,
    guild: i64,
    finished: bool,
) -> anyhow::Result<()> {
    super::gone::forget_unasked(conn, guild).await?;
    // What a copy that was given up had looked at may have changed since.
    sqlx::query(
        "DELETE FROM discord_second_looks
          WHERE channel IN (SELECT snowflake FROM discord_channels WHERE guild_id = ?)",
    )
    .bind(guild)
    .execute(&mut *conn)
    .await?;
    sqlx::query(
        "UPDATE discord_channels SET reopened = state = 'done', again = 0,
                state = CASE WHEN state = 'done' THEN 'checking' WHEN before IS NULL THEN 'waiting' ELSE 'reading' END
          WHERE guild_id = ?1 AND (state = 'no_access' OR (?2 AND state = 'done' AND channel_id IS NOT NULL))",
    )
    .bind(guild)
    .bind(finished)
    .execute(&mut *conn)
    .await?;
    Ok(())
}
