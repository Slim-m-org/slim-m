// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which channels are linked, how, and from where on.

use serde::{Deserialize, Serialize};
use slimm_discord::ids::Snowflake;
use sqlx::Row;
use uuid::Uuid;

use crate::ids::ChannelId;
use crate::store::Store;
use crate::store::discord_import::{from_column, to_column, words};

words!(Mode {
    Replies = "replies",
    Both = "both",
    In = "in",
    Out = "out",
    Off = "off"
});

impl Mode {
    /// What is said on Discord appears here.
    pub(crate) fn comes_in(self) -> bool {
        matches!(self, Self::Replies | Self::Both | Self::In)
    }

    /// Something may go from here to Discord, if only what somebody sends there.
    pub(crate) fn goes_out(self) -> bool {
        matches!(self, Self::Replies | Self::Both | Self::Out)
    }

    /// Everything that is said and done here goes to Discord. Migration 0522 asks the same.
    pub(crate) fn carries_all(self) -> bool {
        matches!(self, Self::Both | Self::Out)
    }
}

/// What a channel is called on one side, and where it stands.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub(crate) struct Look {
    pub name: String,
    pub topic: Option<String>,
    pub category: Option<Uuid>,
}

/// Both sides when they last agreed. Discord writes names in its own way, so they can differ.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub(crate) struct Base {
    pub there: Look,
    pub here: Look,
}

#[derive(Debug, Clone)]
pub(crate) struct LinkedChannel {
    pub id: ChannelId,
    pub snowflake: Option<Snowflake>,
    /// The channel a thread belongs to.
    pub parent: Option<ChannelId>,
    pub mode: Mode,
    /// Messages here up to this number were said before the link.
    pub seq_from: i64,
    pub read_to: Snowflake,
    pub closed_in: Option<String>,
    pub closed_out: Option<String>,
    /// Fewer read it here than there since it last sent something.
    pub is_shut: bool,
    /// Counts every change of who may read it here.
    pub rules: i64,
    /// What was said or changed on Discord before this time stays there.
    pub open_since: i64,
    /// What came from Discord up to here is still being read.
    pub behind_to: Option<Snowflake>,
    pub base: Base,
    pub swept_to: Option<Snowflake>,
    pub is_swept: bool,
    pub problem: Option<String>,
}

/// A channel of the copy that is not linked.
pub(crate) struct Unlinked {
    pub id: ChannelId,
    pub snowflake: Snowflake,
    pub parent: Option<ChannelId>,
}

/// A channel that joins the link.
pub(crate) struct Arming {
    pub id: ChannelId,
    pub snowflake: Snowflake,
    pub parent: Option<ChannelId>,
    pub base: Base,
}

const COLUMNS: &str = "channel_id, snowflake, parent, mode, seq_from, read_to, closed_in, closed_out, is_shut, rules, open_since, behind_to, base, swept_to, is_swept, problem";

fn channel_of(row: &sqlx::sqlite::SqliteRow) -> anyhow::Result<LinkedChannel> {
    let id = |name: &str| -> anyhow::Result<Option<Snowflake>> {
        Ok(row.try_get::<Option<i64>, _>(name)?.map(from_column))
    };
    Ok(LinkedChannel {
        id: row.try_get("channel_id")?,
        snowflake: id("snowflake")?,
        parent: row.try_get("parent")?,
        mode: Mode::parse(row.try_get("mode")?)?,
        seq_from: row.try_get("seq_from")?,
        read_to: from_column(row.try_get("read_to")?),
        closed_in: row.try_get("closed_in")?,
        closed_out: row.try_get("closed_out")?,
        is_shut: row.try_get("is_shut")?,
        rules: row.try_get("rules")?,
        open_since: row.try_get("open_since")?,
        behind_to: id("behind_to")?,
        base: serde_json::from_str(row.try_get("base")?)?,
        swept_to: id("swept_to")?,
        is_swept: row.try_get("is_swept")?,
        problem: row.try_get("problem")?,
    })
}

impl Store {
    /// Fixes where the link of a channel begins: here after what is said so far, there after
    /// where the walk of its copy began. One that is linked already stays as it is.
    pub(crate) async fn arm_discord_channels(&self, channels: &[Arming]) -> anyhow::Result<usize> {
        let mut added = 0;
        for some in channels.chunks(100) {
            let mut tx = self.begin_write().await?;
            for channel in some {
                let done = sqlx::query(
                    "INSERT INTO discord_link_channels (channel_id, snowflake, parent, mode, seq_from, came_from, read_to, base, open_since)
                     SELECT ?1, d.snowflake, ?3,
                            COALESCE((SELECT mode FROM discord_link_channels WHERE channel_id = ?3),
                                     (SELECT mode FROM discord_links WHERE state != 'ended'), 'replies'),
                            COALESCE((SELECT MAX(seq) FROM messages WHERE channel_id = ?1), 0),
                            COALESCE((SELECT MAX(seq) FROM messages WHERE channel_id = ?1), 0),
                            COALESCE(d.top, MAX(((d.seen_at - 1420070400000) << 22) - 1, 0)), ?4,
                            COALESCE((SELECT open_since FROM discord_link_channels WHERE channel_id = ?3), 0)
                       FROM discord_channels d JOIN channels c ON c.id = ?1
                      WHERE d.snowflake = ?2
                     ON CONFLICT DO NOTHING",
                )
                .bind(channel.id)
                .bind(to_column(channel.snowflake))
                .bind(channel.parent)
                .bind(serde_json::to_string(&channel.base)?)
                .execute(&mut *tx)
                .await?;
                added += done.rows_affected() as usize;
            }
            tx.commit().await?;
        }
        Ok(added)
    }

    /// Channels of the copy that live here and are not linked, before their threads. Private
    /// threads (kind 12) never are.
    pub(crate) async fn discord_channels_to_link(
        &self,
        guild: i64,
    ) -> anyhow::Result<Vec<Unlinked>> {
        let rows: Vec<(ChannelId, i64, Option<ChannelId>)> = sqlx::query_as(
            "SELECT c.id, d.snowflake, p.channel_id
               FROM discord_channels d JOIN channels c ON c.id = d.channel_id AND c.deleted_at IS NULL
               LEFT JOIN discord_channels p ON p.snowflake = d.parent AND d.kind IN (10, 11)
              WHERE d.guild_id = ? AND d.state != 'skipped' AND d.kind != 12
                AND (d.kind NOT IN (10, 11) OR p.channel_id IS NOT NULL)
                AND NOT EXISTS (SELECT 1 FROM discord_link_channels l
                                 WHERE l.channel_id = c.id OR l.snowflake = d.snowflake)
              ORDER BY d.kind IN (10, 11), d.snowflake",
        )
        .bind(guild)
        .fetch_all(&self.pool)
        .await?;
        let row = |(id, there, parent)| Unlinked {
            id,
            snowflake: from_column(there),
            parent,
        };
        Ok(rows.into_iter().map(row).collect())
    }

    /// A thread here that is one on Discord as well goes the way of its channel.
    pub(crate) async fn join_discord_thread(
        &self,
        id: ChannelId,
        parent: ChannelId,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO discord_link_channels (channel_id, parent, mode, seq_from, read_to, open_since)
             SELECT ?1, channel_id, mode, 0, 0, open_since FROM discord_link_channels WHERE channel_id = ?2
             ON CONFLICT DO NOTHING",
        )
        .bind(id)
        .bind(parent)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Links a channel or thread that was just made on Discord for one here.
    pub(crate) async fn pair_discord_channel(
        &self,
        id: ChannelId,
        snowflake: Snowflake,
        base: &Base,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO discord_link_channels (channel_id, snowflake, mode, seq_from, read_to, base)
             VALUES (?1, ?2, COALESCE((SELECT mode FROM discord_links WHERE state != 'ended'), 'replies'), 0, ?2, ?3)
             ON CONFLICT (channel_id) DO UPDATE SET snowflake = excluded.snowflake, read_to = excluded.read_to,
                 base = excluded.base",
        )
        .bind(id)
        .bind(to_column(snowflake))
        .bind(serde_json::to_string(base)?)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    pub(crate) async fn discord_link_channels(&self) -> anyhow::Result<Vec<LinkedChannel>> {
        let sql = format!("SELECT {COLUMNS} FROM discord_link_channels ORDER BY snowflake");
        let rows = sqlx::query(sqlx::AssertSqlSafe(sql))
            .fetch_all(&self.pool)
            .await?;
        rows.iter().map(channel_of).collect()
    }

    pub(crate) async fn discord_link_channel_at(
        &self,
        there: Snowflake,
    ) -> anyhow::Result<Option<LinkedChannel>> {
        let sql = format!("SELECT {COLUMNS} FROM discord_link_channels WHERE snowflake = ?");
        let row = sqlx::query(sqlx::AssertSqlSafe(sql))
            .bind(to_column(there))
            .fetch_optional(&self.pool)
            .await?;
        row.as_ref().map(channel_of).transpose()
    }

    pub(crate) async fn discord_link_channel(
        &self,
        id: ChannelId,
    ) -> anyhow::Result<Option<LinkedChannel>> {
        let sql = format!("SELECT {COLUMNS} FROM discord_link_channels WHERE channel_id = ?");
        let row = sqlx::query(sqlx::AssertSqlSafe(sql))
            .bind(id)
            .fetch_optional(&self.pool)
            .await?;
        row.as_ref().map(channel_of).transpose()
    }

    pub(crate) async fn set_discord_link_base(
        &self,
        id: ChannelId,
        base: &Base,
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_link_channels SET base = ? WHERE channel_id = ?")
            .bind(serde_json::to_string(base)?)
            .bind(id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Calls a channel what it is called there, and puts it where it stands there.
    pub(crate) async fn follow_discord_channel(
        &self,
        id: ChannelId,
        look: &Look,
    ) -> anyhow::Result<bool> {
        // Its rules stay as they are, so in another category it is on its own.
        let done = sqlx::query(
            "UPDATE channels SET name = ?2, topic = ?3, category_id = ?4,
                    permissions_synced = CASE WHEN category_id IS ?4 THEN permissions_synced ELSE 0 END
              WHERE id = ?1 AND deleted_at IS NULL AND kind != 'dm'",
        )
        .bind(id)
        .bind(&look.name)
        .bind(&look.topic)
        .bind(look.category)
        .execute(&self.writer)
        .await?;
        Ok(done.rows_affected() == 1)
    }

    /// Channels of the link that are deleted here. A thread that hangs off no message is only
    /// kept out of sight until one comes, and stays.
    pub(crate) async fn deleted_link_channels(&self) -> anyhow::Result<Vec<LinkedChannel>> {
        let sql = format!(
            "SELECT {COLUMNS} FROM discord_link_channels
              WHERE channel_id IN (SELECT c.id FROM channels c WHERE c.deleted_at IS NOT NULL
                 AND (c.parent_message_id IS NOT NULL OR discord_link_channels.parent IS NULL)
                 AND NOT EXISTS (SELECT 1 FROM messages m WHERE m.id = c.parent_message_id AND m.deleted_at IS NOT NULL))"
        );
        let rows = sqlx::query(sqlx::AssertSqlSafe(sql))
            .fetch_all(&self.pool)
            .await?;
        rows.iter().map(channel_of).collect()
    }

    /// Channels somebody made here since `since` that neither the copy nor the link knows.
    pub(crate) async fn channels_new_to_discord(
        &self,
        since: i64,
    ) -> anyhow::Result<Vec<(ChannelId, i64)>> {
        Ok(sqlx::query_as(
            "SELECT id, created_at FROM channels c
              WHERE deleted_at IS NULL AND kind IN ('text', 'voice') AND parent_message_id IS NULL
                AND private_under IS NULL
                AND room_owner_id IS NULL AND room_lobby_id IS NULL AND created_at >= ?
                AND NOT EXISTS (SELECT 1 FROM discord_link_channels l WHERE l.channel_id = c.id)
                AND NOT EXISTS (SELECT 1 FROM discord_channels d WHERE d.channel_id = c.id)
              ORDER BY created_at, id",
        )
        .bind(since)
        .fetch_all(&self.pool)
        .await?)
    }

    /// Whether the copy decided about a channel of Discord before: brought it or left it out.
    pub(crate) async fn is_discord_channel_known(&self, there: Snowflake) -> anyhow::Result<bool> {
        Ok(
            sqlx::query_scalar(
                "SELECT EXISTS (SELECT 1 FROM discord_channels WHERE snowflake = ?)",
            )
            .bind(to_column(there))
            .fetch_one(&self.pool)
            .await?,
        )
    }

    /// What went wrong in a channel last; `None` once it goes well again.
    pub(crate) async fn set_discord_link_problem(
        &self,
        id: ChannelId,
        problem: Option<&str>,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_link_channels SET problem = ?2 WHERE channel_id = ?1 AND problem IS NOT ?2",
        )
        .bind(id)
        .bind(problem)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Everything of Discord up to this message was dealt with.
    pub(crate) async fn discord_link_read_to(
        &self,
        id: ChannelId,
        message: Snowflake,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_link_channels SET read_to = ?2 WHERE channel_id = ?1 AND read_to < ?2",
        )
        .bind(id)
        .bind(to_column(message))
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// How far down the slow second look has come; `None` begins it again from the top.
    pub(crate) async fn discord_link_swept(
        &self,
        id: ChannelId,
        to: Option<Snowflake>,
        is_done: bool,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_link_channels SET swept_to = ?2, is_swept = ?3 WHERE channel_id = ?1",
        )
        .bind(id)
        .bind(to.map(to_column))
        .bind(is_done)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// After a gap everything is looked through once more, or `only` where something happened.
    pub(crate) async fn restart_discord_link_sweep(
        &self,
        only: Option<Vec<u64>>,
    ) -> anyhow::Result<()> {
        let only = only.map(|ids| serde_json::json!(ids).to_string());
        sqlx::query(
            "UPDATE discord_link_channels SET swept_to = NULL, is_swept = 0
              WHERE ?1 IS NULL OR snowflake IN (SELECT value FROM json_each(?1))",
        )
        .bind(only)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Takes a channel and its threads out of the link; what is here stays.
    pub(crate) async fn unlink_discord_channel(&self, id: ChannelId) -> anyhow::Result<()> {
        sqlx::query("DELETE FROM discord_link_outbox WHERE channel_id IN (SELECT channel_id FROM discord_link_channels WHERE channel_id = ?1 OR parent = ?1)")
            .bind(id)
            .execute(&self.writer)
            .await?;
        sqlx::query("DELETE FROM discord_link_channels WHERE channel_id = ?1 OR parent = ?1")
            .bind(id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }
}
