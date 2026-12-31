// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How much of a server is here, for whoever watches a copy. Asked every few seconds, so files are
//! counted where they are written and never by looking at all of them.

use std::collections::HashMap;

use slimm_discord::ids::Snowflake;
use sqlx::SqliteConnection;
use uuid::Uuid;

use super::{FIRST_LIVE_SEQ, from_column, to_column};
use crate::store::Store;

/// The object under a server's own number that holds how many of its files came.
const FILES: &str = "files_here";

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, sqlx::FromRow)]
pub(crate) struct Brought {
    pub roles: i64,
    pub emojis: i64,
    pub files: i64,
    pub bytes: i64,
}

impl Store {
    pub(crate) async fn brought_from_discord(&self, guild: i64) -> anyhow::Result<Brought> {
        Ok(sqlx::query_as(
            "SELECT (SELECT COUNT(*) FROM discord_objects WHERE kind = 'role_here' AND guild_id = ?1) AS roles,
                    (SELECT COUNT(*) FROM discord_objects WHERE kind = 'emoji_here' AND guild_id = ?1) AS emojis,
                    COALESCE(f.raw ->> 'files', 0) AS files, COALESCE(f.raw ->> 'bytes', 0) AS bytes
               FROM (SELECT 1) LEFT JOIN discord_objects f ON f.kind = ?2 AND f.snowflake = ?1",
        )
        .bind(guild)
        .bind(FILES)
        .fetch_one(&self.pool)
        .await?)
    }

    /// Counts the files that came before anybody counted them, once for each server.
    pub(crate) async fn begin_counting_discord_files(&self, guild: i64) -> anyhow::Result<()> {
        let is_counted =
            "SELECT EXISTS (SELECT 1 FROM discord_objects WHERE kind = ? AND snowflake = ?)";
        let is_counted = sqlx::query_scalar(is_counted).bind(FILES).bind(guild);
        if is_counted.fetch_one(&self.pool).await? {
            return Ok(());
        }
        // From the channels on: what members sent here has a higher number and is not Discord's.
        let (files, bytes): (i64, i64) = sqlx::query_as(
            "SELECT COUNT(*), COALESCE(SUM(MAX(a.size, a.full_size)), 0)
               FROM discord_channels d
               CROSS JOIN messages m ON m.channel_id = d.channel_id AND m.seq < ?
               CROSS JOIN message_attachments l ON l.message_id = m.id
               JOIN attachments a ON a.sha256 = l.sha256
              WHERE d.guild_id = ?",
        )
        .bind(FIRST_LIVE_SEQ)
        .bind(guild)
        .fetch_one(&self.pool)
        .await?;
        let mut tx = self.begin_write().await?;
        count_files(&mut tx, guild, (files, bytes)).await?;
        tx.commit().await?;
        Ok(())
    }

    /// Whether this copy has not told of the end of this step before, which it has from now on.
    pub(crate) async fn is_first_told(
        &self,
        import: Uuid,
        guild: i64,
        step: &str,
    ) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "INSERT INTO discord_objects (kind, snowflake, guild_id, raw)
             VALUES (?1, ?2, ?2, json_object('import', ?3))
             ON CONFLICT DO UPDATE SET raw = excluded.raw WHERE raw != excluded.raw",
        )
        .bind(step)
        .bind(guild)
        .bind(import.to_string())
        .execute(&self.writer)
        .await?;
        Ok(done.rows_affected() == 1)
    }

    /// Channels without threads and categories.
    pub(crate) async fn count_discord_rooms(&self, guild: i64) -> anyhow::Result<i64> {
        Ok(sqlx::query_scalar(
            "SELECT COUNT(*) FROM discord_channels
              WHERE guild_id = ? AND kind NOT IN (4, 10, 11, 12) AND state != 'skipped'",
        )
        .bind(guild)
        .fetch_one(&self.pool)
        .await?)
    }

    /// Messages of a channel and its threads that are here.
    pub(crate) async fn count_copied_in_family(&self, head: Snowflake) -> anyhow::Result<i64> {
        Ok(sqlx::query_scalar(
            "SELECT COALESCE(SUM(copied), 0) FROM discord_channels WHERE snowflake = ?1 OR parent = ?1",
        )
        .bind(to_column(head))
        .fetch_one(&self.pool)
        .await?)
    }

    /// What these are called, but for private threads.
    pub(crate) async fn names_of_open_discord_channels(
        &self,
        channels: impl Iterator<Item = Snowflake>,
    ) -> anyhow::Result<HashMap<Snowflake, String>> {
        let channels: Vec<i64> = channels.map(to_column).collect();
        if channels.is_empty() {
            return Ok(HashMap::new());
        }
        let names: Vec<(i64, String)> = sqlx::query_as(
            "SELECT snowflake, name FROM discord_channels
              WHERE snowflake IN (SELECT value FROM json_each(?)) AND kind != 12",
        )
        .bind(serde_json::to_string(&channels)?)
        .fetch_all(&self.pool)
        .await?;
        let names = names.into_iter();
        Ok(names.map(|(id, name)| (from_column(id), name)).collect())
    }
}

/// Adds files that came, in the write that hangs them on their messages.
pub(super) async fn count_files(
    conn: &mut SqliteConnection,
    guild: i64,
    (files, bytes): (i64, i64),
) -> anyhow::Result<()> {
    sqlx::query(
        "INSERT INTO discord_objects (kind, snowflake, guild_id, raw)
         VALUES (?1, ?2, ?2, json_object('files', ?3, 'bytes', ?4))
         ON CONFLICT DO UPDATE SET raw = json_object('files', (raw ->> 'files') + ?3, 'bytes', (raw ->> 'bytes') + ?4)",
    )
    .bind(FILES)
    .bind(guild)
    .bind(files)
    .bind(bytes)
    .execute(conn)
    .await?;
    Ok(())
}
