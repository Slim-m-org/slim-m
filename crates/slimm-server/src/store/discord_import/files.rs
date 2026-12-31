// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files of copied messages: fetched after their message, so text never waits for them.

use crate::media::VideoSize;
use crate::store::video_sizes::insert_video_size;
use slimm_discord::ids::Snowflake;
use sqlx::{Row, SqliteConnection};
use uuid::Uuid;

use super::brought::count_files;
use super::jobs::{Note, write_notes};
use super::lost::{Lost, tell_lost};
use super::{Origin, from_column, links, to_column};
use crate::ids::MessageId;
use crate::store::Store;
use crate::store::attachment_originals::insert_attachment;
use crate::store::smaller::note_new_file;

#[derive(Debug, Clone)]
pub(crate) struct OpenFile {
    pub id: i64,
    pub message_id: MessageId,
    pub snowflake: Snowflake,
    pub channel: Snowflake,
    pub address: String,
    pub filename: String,
    pub tries: i64,
    /// Its place among the files of the message.
    pub position: i64,
    /// As Discord says, so no more than a guess until it is here.
    pub size: i64,
    pub gif: Option<OpenGif>,
    /// The message only links to it.
    pub is_link: bool,
    /// Its address did, and Discord gives no new ones.
    pub has_run_out: bool,
}

/// Which file is meant. SQLite gives the number of one that is done to a new one, so a number
/// alone may name another file by the time this one is here.
#[derive(Debug, Clone, Copy)]
pub(crate) struct FileRow {
    pub id: i64,
    pub message_id: MessageId,
    pub position: i64,
}

impl OpenFile {
    pub fn row(&self) -> FileRow {
        FileRow {
            id: self.id,
            message_id: self.message_id,
            position: self.position,
        }
    }

    /// Whether its number is its own: a gif has that of its message, and a sticker is a path.
    pub fn is_upload(&self) -> bool {
        self.gif.is_none() && self.address.contains("://")
    }
}

/// A file that is the gif of a link.
#[derive(Debug, Clone)]
pub(crate) struct OpenGif {
    /// Another address of the same video.
    pub elsewhere: Option<String>,
}

/// The problem of a file that was not wanted because there is no room for all of them.
pub(crate) const LEFT_OUT: &str = "left out";
/// The problem of a linked file that nobody could ask Discord for.
pub(crate) const NO_NEW_ADDRESS: &str =
    "its address ran out, and Discord gave no new one this time; the next copy asks again";

#[derive(Debug, Clone)]
pub(crate) struct StoredFile {
    pub sha256: Vec<u8>,
    pub size: i64,
    pub content_type: String,
    pub filename: String,
    /// What was sent, when a smaller file is stored for it; else 0. Only for a file that is new.
    pub full_size: i64,
    /// The digest of that smaller file.
    pub small_sha256: Option<Vec<u8>>,
    /// No pass over the stored files has to look at it again.
    pub is_seen: bool,
}

impl Store {
    /// The next files after `after`, oldest wish first: what messages link to, or all others.
    pub(crate) async fn open_discord_files(
        &self,
        after: i64,
        limit: i64,
        is_link: bool,
    ) -> anyhow::Result<Vec<OpenFile>> {
        let rows = sqlx::query(
            "SELECT id, message_id, snowflake, channel, address, filename, tries, position, size, gif_link, gif_elsewhere, is_link
               FROM discord_import_files WHERE problem IS NULL AND id > ? AND is_link = ? ORDER BY id LIMIT ?",
        )
        .bind(after)
        .bind(is_link)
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
            "SELECT id, message_id, snowflake, channel, address, filename, tries, position, size, gif_link, gif_elsewhere, is_link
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

    /// What Discord said of one, or nobody, is wrong.
    pub(crate) async fn know_discord_file_size(
        &self,
        row: FileRow,
        size: i64,
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_import_files SET size = ? WHERE id = ? AND message_id = ?")
            .bind(size)
            .bind(row.id)
            .bind(row.message_id)
            .execute(&self.writer)
            .await?;
        Ok(())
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
    /// had already, because slim-m keeps the same bytes once per message. One that nobody waits
    /// for any more is passed over. `videos` holds what the videos among them said, so that no
    /// reader sees one without its size. `notes` go into the report of `import` with the files,
    /// so that a restart in between counts nothing twice and leaves nothing out.
    pub(crate) async fn finish_discord_files(
        &self,
        guild: i64,
        files: &[(FileRow, StoredFile)],
        videos: &[(&[u8], Option<VideoSize>)],
        origin: Origin,
        (import, notes): (Uuid, &[Note]),
    ) -> anyhow::Result<i64> {
        let (mut twice, mut came) = (0, (0, 0));
        let mut tx = self.begin_write().await?;
        for (row, file) in files {
            insert_attachment(
                &mut tx,
                &file.sha256,
                file.size,
                &file.content_type,
                &file.filename,
                None,
            )
            .await?;
            if file.is_seen || file.full_size > 0 {
                let digest = file.small_sha256.as_deref();
                let small = digest.map(|digest| (file.full_size, digest));
                note_new_file(&mut tx, &file.sha256, small).await?;
            }
            if let Some((_, size)) = videos.iter().find(|(sha256, _)| *sha256 == file.sha256) {
                insert_video_size(&mut *tx, &file.sha256, *size).await?;
            }
            if !is_open(&mut tx, row).await? {
                continue;
            }
            // A picture that says it is a voice message stays a file.
            let sounds = file.content_type.starts_with("audio/");
            let linked = sqlx::query(
                "INSERT INTO message_attachments
                     (message_id, sha256, position, filename, spoiler, voice_duration_ms, voice_waveform,
                      gif_link, gif_width, gif_height)
                 SELECT message_id, ?1, position, ?2, spoiler,
                        CASE WHEN ?3 THEN duration_ms END, CASE WHEN ?3 THEN waveform END,
                        gif_link, gif_width, gif_height
                   FROM discord_import_files WHERE id = ?4
                 ON CONFLICT DO NOTHING",
            )
            .bind(&file.sha256)
            .bind(&file.filename)
            .bind(sounds)
            .bind(row.id)
            .execute(&mut *tx)
            .await?;
            twice += i64::from(linked.rows_affected() == 0);
            // The bytes taken from Discord, which a smaller file has fewer of.
            came = (came.0 + 1, came.1 + file.size.max(file.full_size));
            tell_lost(&mut tx, row.id, origin, Lost::Came).await?;
            if origin == Origin::Discord {
                links::came(&mut tx, row.id, &file.sha256).await?;
            }
            sqlx::query("DELETE FROM discord_import_files WHERE id = ?")
                .bind(row.id)
                .execute(&mut *tx)
                .await?;
        }
        write_notes(&mut tx, import, notes).await?;
        count_files(&mut tx, guild, came).await?;
        tx.commit().await?;
        Ok(twice)
    }

    /// One more failed try; with `problem` it was the last and the report names it. A message that
    /// lacks a gif still has its link, so nothing is written under it, nor where a later copy may
    /// still bring the file.
    pub(crate) async fn fail_discord_file(
        &self,
        row: FileRow,
        problem: Option<&str>,
        origin: Origin,
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        if !is_open(&mut tx, &row).await? {
            return Ok(());
        }
        sqlx::query("UPDATE discord_import_files SET tries = tries + 1, problem = ? WHERE id = ?")
            .bind(problem)
            .bind(row.id)
            .execute(&mut *tx)
            .await?;
        let is_lost = problem.is_some_and(|why| ![LEFT_OUT, NO_NEW_ADDRESS].contains(&why));
        if is_lost && !is_gif(&mut tx, row.id).await? {
            tell_lost(&mut tx, row.id, origin, Lost::Failed).await?;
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

    /// Copied emoji that are still here: Discord's number, id and name. Of one server only those that
    /// it brought, and not what somebody had added before.
    pub(crate) async fn discord_emoji(
        &self,
        guild: Option<i64>,
    ) -> anyhow::Result<Vec<(Snowflake, uuid::Uuid, String)>> {
        let known: Vec<(i64, String)> = sqlx::query_as(
            "SELECT snowflake, json_extract(raw, '$.id') FROM discord_objects
              WHERE kind = 'emoji_here' AND (?1 IS NULL OR guild_id = ?1 AND raw ->> '$.was_here' IS NULL)",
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

async fn is_open(conn: &mut SqliteConnection, row: &FileRow) -> anyhow::Result<bool> {
    let sql = "SELECT EXISTS (SELECT 1 FROM discord_import_files WHERE id = ? AND message_id = ? AND position = ?)";
    let found = sqlx::query_scalar(sql)
        .bind(row.id)
        .bind(row.message_id)
        .bind(row.position);
    Ok(found.fetch_one(conn).await?)
}

async fn is_gif(conn: &mut SqliteConnection, file: i64) -> anyhow::Result<bool> {
    let sql = "SELECT gif_link IS NOT NULL FROM discord_import_files WHERE id = ?";
    Ok(sqlx::query_scalar(sql).bind(file).fetch_one(conn).await?)
}

pub(super) fn open_file(row: &sqlx::sqlite::SqliteRow) -> anyhow::Result<OpenFile> {
    Ok(OpenFile {
        id: row.try_get("id")?,
        message_id: row.try_get("message_id")?,
        snowflake: from_column(row.try_get("snowflake")?),
        channel: from_column(row.try_get("channel")?),
        address: row.try_get("address")?,
        filename: row.try_get("filename")?,
        tries: row.try_get("tries")?,
        position: row.try_get("position")?,
        size: row.try_get("size")?,
        gif: match row.try_get::<Option<String>, _>("gif_link")? {
            Some(_) => Some(OpenGif {
                elsewhere: row.try_get("gif_elsewhere")?,
            }),
            None => None,
        },
        is_link: row.try_get("is_link")?,
        has_run_out: false,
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
