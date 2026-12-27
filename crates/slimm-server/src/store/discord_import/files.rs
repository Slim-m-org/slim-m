// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files of copied messages: fetched after their message, so text never waits for them.

use slimm_discord::ids::Snowflake;
use sqlx::{Row, SqliteConnection};

use super::lost::{Lost, tell_lost};
use super::structure::note_here;
use super::{Origin, from_column, to_column};
use crate::ids::MessageId;
use crate::store::attachment_originals::insert_attachment;
use crate::store::{Store, now_ms};

#[derive(Debug, Clone)]
pub(crate) struct OpenFile {
    pub id: i64,
    pub message_id: MessageId,
    pub channel: Snowflake,
    pub address: String,
    pub filename: String,
    pub tries: i64,
    /// Its place among the files of the message.
    pub position: i64,
    /// As Discord says, so no more than a guess until it is here.
    pub size: i64,
}

/// The problem of a file that was not wanted because there is no room for all of them.
const LEFT_OUT: &str = "left out";

#[derive(Debug, Clone)]
pub(crate) struct StoredFile<'a> {
    pub sha256: &'a [u8],
    pub size: i64,
    pub content_type: &'a str,
    pub filename: &'a str,
}

impl Store {
    /// The next files after `after`, oldest wish first.
    pub(crate) async fn open_discord_files(
        &self,
        after: i64,
        limit: i64,
    ) -> anyhow::Result<Vec<OpenFile>> {
        let rows = sqlx::query(
            "SELECT id, message_id, channel, address, filename, tries, position, size
               FROM discord_import_files WHERE problem IS NULL AND id > ? ORDER BY id LIMIT ?",
        )
        .bind(after)
        .bind(limit)
        .fetch_all(&self.pool)
        .await?;
        rows.iter().map(open_file).collect()
    }

    /// The same, those of the newest message first. A sticker or a forwarded file is older than its message.
    pub(crate) async fn newest_discord_files(
        &self,
        before: Option<(MessageId, i64)>,
        limit: i64,
    ) -> anyhow::Result<Vec<OpenFile>> {
        let (message, position) = before.unzip();
        let rows = sqlx::query(
            "SELECT id, message_id, channel, address, filename, tries, position, size
               FROM discord_import_files
              WHERE problem IS NULL AND (?1 IS NULL OR (message_id, position) < (?1, ?2))
              ORDER BY message_id DESC, position DESC LIMIT ?3",
        )
        .bind(message)
        .bind(position)
        .bind(limit)
        .fetch_all(&self.pool)
        .await?;
        rows.iter().map(open_file).collect()
    }

    /// Passes over one file, or over all that still wait.
    pub(crate) async fn leave_out_discord_files(&self, only: Option<i64>) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_import_files SET problem = ?1 WHERE problem IS NULL AND (?2 IS NULL OR id = ?2)",
        )
        .bind(LEFT_OUT)
        .bind(only)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// How many files were passed over.
    pub(crate) async fn left_out_discord_files(&self) -> anyhow::Result<i64> {
        let sql = "SELECT COUNT(*) FROM discord_import_files WHERE problem = ?";
        let count = sqlx::query_scalar(sql).bind(LEFT_OUT);
        Ok(count.fetch_one(&self.pool).await?)
    }

    /// Hangs stored files on their messages, in one transaction. Returns how many of them a message
    /// had already, because slim-m keeps the same bytes once per message.
    pub(crate) async fn finish_discord_files(
        &self,
        files: &[(i64, StoredFile<'_>)],
        origin: Origin,
    ) -> anyhow::Result<i64> {
        let mut twice = 0;
        let mut tx = self.begin_write().await?;
        for (id, file) in files {
            insert_attachment(
                &mut tx,
                file.sha256,
                file.size,
                file.content_type,
                file.filename,
                None,
            )
            .await?;
            // A picture that says it is a voice message stays a file.
            let sounds = file.content_type.starts_with("audio/");
            let linked = sqlx::query(
                "INSERT INTO message_attachments
                     (message_id, sha256, position, filename, spoiler, voice_duration_ms, voice_waveform)
                 SELECT message_id, ?1, position, ?2, spoiler,
                        CASE WHEN ?3 THEN duration_ms END, CASE WHEN ?3 THEN waveform END
                   FROM discord_import_files WHERE id = ?4
                 ON CONFLICT DO NOTHING",
            )
            .bind(file.sha256)
            .bind(file.filename)
            .bind(sounds)
            .bind(id)
            .execute(&mut *tx)
            .await?;
            twice += i64::from(linked.rows_affected() == 0);
            tell_lost(&mut tx, *id, origin, Lost::Came).await?;
            sqlx::query("DELETE FROM discord_import_files WHERE id = ?")
                .bind(id)
                .execute(&mut *tx)
                .await?;
        }
        tx.commit().await?;
        Ok(twice)
    }

    /// One more failed try; with `problem` it was the last and the report names it.
    pub(crate) async fn fail_discord_file(
        &self,
        id: i64,
        problem: Option<&str>,
        origin: Origin,
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        sqlx::query("UPDATE discord_import_files SET tries = tries + 1, problem = ? WHERE id = ?")
            .bind(problem)
            .bind(id)
            .execute(&mut *tx)
            .await?;
        if problem.is_some() {
            tell_lost(&mut tx, id, origin, Lost::Failed).await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// Addresses run out after a day; the message, read again, has new ones.
    pub(crate) async fn renew_discord_files(
        &self,
        message: MessageId,
        files: &[(Snowflake, String)],
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        for (id, address) in files {
            sqlx::query("UPDATE discord_import_files SET address = ? WHERE message_id = ? AND snowflake = ? AND problem IS NULL")
                .bind(address)
                .bind(message)
                .bind(to_column(*id))
                .execute(&mut *tx)
                .await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// How many files of one server could not be fetched, and the commonest names and reasons.
    pub(crate) async fn failed_discord_file_groups(
        &self,
        guild: i64,
        limit: i64,
    ) -> anyhow::Result<(i64, Vec<(String, String, i64)>)> {
        let total = sqlx::query_scalar(
            "SELECT COUNT(*) FROM discord_import_files WHERE problem IS NOT NULL
                AND problem != ? AND channel IN (SELECT snowflake FROM discord_channels WHERE guild_id = ?)",
        )
        .bind(LEFT_OUT)
        .bind(guild)
        .fetch_one(&self.pool)
        .await?;
        let groups = sqlx::query_as(
            "SELECT filename, problem, COUNT(*) FROM discord_import_files WHERE problem IS NOT NULL
                AND problem != ? AND channel IN (SELECT snowflake FROM discord_channels WHERE guild_id = ?)
              GROUP BY filename, problem ORDER BY COUNT(*) DESC, filename, problem LIMIT ?",
        )
        .bind(LEFT_OUT)
        .bind(guild)
        .bind(limit)
        .fetch_all(&self.pool)
        .await?;
        Ok((total, groups))
    }

    /// An emoji under the id its Discord number gives, so old reactions find it.
    pub(crate) async fn place_discord_emoji(
        &self,
        (guild, snowflake): (Snowflake, Snowflake),
        id: uuid::Uuid,
        name: &str,
        file: &StoredFile<'_>,
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        insert_attachment(
            &mut tx,
            file.sha256,
            file.size,
            file.content_type,
            file.filename,
            None,
        )
        .await?;
        let done = sqlx::query(
            "INSERT INTO custom_emoji (id, name, sha256, created_at)
             SELECT ?, ?, ?, ? WHERE NOT EXISTS (SELECT 1 FROM space_settings
              WHERE id = 1 AND custom_emoji_limit > 0 AND custom_emoji_limit
                  <= (SELECT COUNT(*) FROM custom_emoji WHERE bot_id IS NULL))
             ON CONFLICT DO NOTHING",
        )
        .bind(id)
        .bind(name)
        .bind(file.sha256)
        .bind(now_ms())
        .execute(&mut *tx)
        .await?;
        if done.rows_affected() == 1 {
            note_here(&mut tx, ("emoji_here", guild), snowflake, id).await?;
        }
        tx.commit().await?;
        Ok(done.rows_affected() == 1)
    }

    /// Copied emoji that are still here, of one server or of all: Discord's number, id and name.
    pub(crate) async fn discord_emoji(
        &self,
        guild: Option<i64>,
    ) -> anyhow::Result<Vec<(Snowflake, uuid::Uuid, String)>> {
        let known: Vec<(i64, String)> = sqlx::query_as(
            "SELECT snowflake, json_extract(raw, '$.id') FROM discord_objects
              WHERE kind = 'emoji_here' AND (?1 IS NULL OR guild_id = ?1)",
        )
        .bind(guild)
        .fetch_all(&self.pool)
        .await?;
        let here: std::collections::HashMap<uuid::Uuid, String> =
            sqlx::query_as("SELECT id, name FROM custom_emoji")
                .fetch_all(&self.pool)
                .await?
                .into_iter()
                .collect();
        Ok(known
            .into_iter()
            .filter_map(|(snowflake, id)| {
                let id = uuid::Uuid::parse_str(&id).ok()?;
                Some((from_column(snowflake), id, here.get(&id)?.clone()))
            })
            .collect())
    }
}

fn open_file(row: &sqlx::sqlite::SqliteRow) -> anyhow::Result<OpenFile> {
    Ok(OpenFile {
        id: row.try_get("id")?,
        message_id: row.try_get("message_id")?,
        channel: from_column(row.try_get("channel")?),
        address: row.try_get("address")?,
        filename: row.try_get("filename")?,
        tries: row.try_get("tries")?,
        position: row.try_get("position")?,
        size: row.try_get("size")?,
    })
}

/// Gives failed files another chance when a copy is started again.
pub(super) async fn retry_files(conn: &mut SqliteConnection) -> anyhow::Result<()> {
    sqlx::query(
        "UPDATE discord_import_files SET problem = NULL, tries = 0 WHERE problem IS NOT NULL",
    )
    .execute(conn)
    .await?;
    Ok(())
}
