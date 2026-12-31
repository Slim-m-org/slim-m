// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files that copied messages name by a link to Discord's own store.

use serde_json::{Map, Value};
use slimm_discord::ids::Snowflake;
use slimm_discord::text::{file_path, without_file_link};
use sqlx::{FromRow, Row, Sqlite, SqliteConnection, Transaction};

use super::files::{FileRow, LEFT_OUT, NO_NEW_ADDRESS};
use super::gifs::EarlierMessage;
use super::lost::{split_lost, with_line};
use super::names_out::change_forward;
use super::pages::PlacedMessage;
use super::{from_column, to_column};
use crate::ids::{ChannelId, MessageId};
use crate::store::{Store, now_ms};

const HUNG_AT_ONCE: i64 = 500;

/// A file that waits, and the bytes that came for another message.
pub(crate) struct FileHere {
    pub row: FileRow,
    pub sha256: Vec<u8>,
    pub size: i64,
    pub content_type: String,
    pub filename: String,
}

impl Store {
    /// Copied messages of one server that nobody edited here and that name a file in some store,
    /// each with the place to go on after.
    pub(crate) async fn discord_messages_with_file_links(
        &self,
        guild: i64,
        after: i64,
        limit: i64,
    ) -> anyhow::Result<Vec<(i64, EarlierMessage)>> {
        let rows = sqlx::query(
            "SELECT m.rowid AS place, m.id, c.snowflake AS channel,
                    COALESCE(f.origin_content, m.content) AS text, COALESCE(e.body, '{}') AS extras,
                    1 + MAX(COALESCE((SELECT MAX(position) FROM message_attachments a WHERE a.message_id = m.id), -1),
                            COALESCE((SELECT MAX(position) FROM discord_import_files w WHERE w.message_id = m.id), -1))
                        AS position
               FROM messages m
               CROSS JOIN discord_channels c ON c.channel_id = m.channel_id
               LEFT JOIN message_forwards f ON f.message_id = m.id
               LEFT JOIN imported_message_extras e ON e.message_id = m.id
              WHERE m.rowid > ?1 AND c.guild_id = ?2 AND m.deleted_at IS NULL
                AND instr(COALESCE(f.origin_content, m.content), 'attachments/') > 0
                AND NOT EXISTS (SELECT 1 FROM message_edits x WHERE x.message_id = m.id)
              ORDER BY m.rowid LIMIT ?3",
        )
        .bind(after)
        .bind(guild)
        .bind(limit)
        .fetch_all(&self.pool)
        .await?;
        let rows = rows.iter();
        rows.map(|row| Ok((row.try_get("place")?, EarlierMessage::from_row(row)?)))
            .collect()
    }

    /// Where the upload that a link names is, and its size, while it still waits.
    pub(crate) async fn open_discord_upload(
        &self,
        file: Snowflake,
        link: &str,
    ) -> anyhow::Result<Option<(String, i64)>> {
        let found: Vec<(String, i64)> = sqlx::query_as(
            "SELECT address, size FROM discord_import_files
              WHERE snowflake = ? AND problem IS NULL AND is_link = 0 AND gif_link IS NULL",
        )
        .bind(to_column(file))
        .fetch_all(&self.pool)
        .await?;
        let path = file_path(link);
        let mut found = found.into_iter();
        Ok(found.find(|(address, _)| path.is_some() && file_path(address) == path))
    }

    /// Files that wait, or were passed over for want of room or of an address, and need neither:
    /// they are here. What a link names has more to it than its number, and all of it must fit.
    pub(crate) async fn waiting_files_that_are_here(
        &self,
        only: Option<&[i64]>,
    ) -> anyhow::Result<Vec<FileHere>> {
        let only = only.map(serde_json::to_string).transpose()?;
        let rows = sqlx::query(
            "SELECT w.id, w.message_id, w.position, w.filename, a.sha256, MAX(a.size, a.full_size) AS size, a.content_type
               FROM discord_import_files w
               JOIN copied_files k ON k.snowflake = w.snowflake
               JOIN attachments a ON a.sha256 = k.sha256
              WHERE (w.problem IS NULL OR w.problem IN (?1, ?4)) AND w.gif_link IS NULL
                AND (w.is_link = 0
                     OR substr(substr(w.address, 1, instr(w.address || '?', '?') - 1), -length(k.path)) = k.path)
                AND (?2 IS NULL OR w.id IN (SELECT value FROM json_each(?2)))
              LIMIT ?3",
        )
        .bind(LEFT_OUT)
        .bind(only)
        .bind(HUNG_AT_ONCE)
        .bind(NO_NEW_ADDRESS)
        .fetch_all(&self.pool)
        .await?;
        rows.iter()
            .map(|row| {
                Ok(FileHere {
                    row: FileRow {
                        id: row.try_get("id")?,
                        message_id: row.try_get("message_id")?,
                        position: row.try_get("position")?,
                    },
                    sha256: row.try_get("sha256")?,
                    size: row.try_get("size")?,
                    content_type: row.try_get("content_type")?,
                    filename: row.try_get("filename")?,
                })
            })
            .collect()
    }
}

/// Keeps which bytes a file of Discord's is, and takes the link to it out of a message that says
/// nothing else and was not edited here. Before the file's row is deleted.
pub(super) async fn came(
    conn: &mut Transaction<'_, Sqlite>,
    file: i64,
    sha256: &[u8],
) -> anyhow::Result<()> {
    // A gif has the number of its message, and a sticker's picture may be replaced by a better one.
    let known: Option<(i64, String)> = sqlx::query_as(
        "SELECT snowflake, address FROM discord_import_files WHERE id = ? AND gif_link IS NULL",
    )
    .bind(file)
    .fetch_optional(&mut **conn)
    .await?;
    if let Some((snowflake, address)) = &known
        && let Some(path) = file_path(address)
    {
        sqlx::query(
            "INSERT INTO copied_files (snowflake, path, sha256) VALUES (?, ?, ?)
             ON CONFLICT (snowflake) DO UPDATE SET path = excluded.path, sha256 = excluded.sha256",
        )
        .bind(snowflake)
        .bind(path)
        .bind(sha256)
        .execute(&mut **conn)
        .await?;
    }
    type Said = (
        i64,
        MessageId,
        ChannelId,
        String,
        Option<String>,
        Option<String>,
    );
    let said: Option<Said> = sqlx::query_as(
        "SELECT w.snowflake, m.id, m.channel_id, m.content, f.origin_content, e.body
           FROM discord_import_files w JOIN messages m ON m.id = w.message_id
           LEFT JOIN message_forwards f ON f.message_id = m.id
           LEFT JOIN imported_message_extras e ON e.message_id = m.id
          WHERE w.id = ? AND w.is_link = 1 AND m.deleted_at IS NULL
            AND NOT EXISTS (SELECT 1 FROM message_edits x WHERE x.message_id = m.id)",
    )
    .bind(file)
    .fetch_optional(&mut **conn)
    .await?;
    let Some((snowflake, message, channel, content, forwarded, extras)) = said else {
        return Ok(());
    };
    let snowflake = from_column(snowflake);
    let extras: Map<String, Value> = match &extras {
        Some(extras) => serde_json::from_str(extras)?,
        None => Map::new(),
    };
    let (words, note) = split_lost(&content, &extras);
    let words = without_file_link(words, snowflake);
    let words = words.map(|words| with_line(&words, note.trim_start_matches('\n')));
    let forwarded = forwarded.and_then(|said| without_file_link(&said, snowflake));
    if let Some(words) = &words {
        sqlx::query("UPDATE messages SET content = ? WHERE id = ?")
            .bind(words)
            .bind(message)
            .execute(&mut **conn)
            .await?;
    }
    if let Some(said) = &forwarded {
        sqlx::query("UPDATE message_forwards SET origin_content = ? WHERE message_id = ?")
            .bind(said)
            .bind(message)
            .execute(&mut **conn)
            .await?;
    }
    pass_on(conn, message, (&content, words.as_deref()), sha256).await?;
    // Also without a new text: an app may have read the message long before its file came.
    crate::store::message_ops::insert_message_op(conn, channel, message, "edit", None, now_ms())
        .await?;
    Ok(())
}

/// Forwards made here took over what the message said and had then: they get the file as well, and
/// its new text where it has one. One that Discord sent has a file of its own.
async fn pass_on(
    conn: &mut Transaction<'_, Sqlite>,
    message: MessageId,
    (before, now): (&str, Option<&str>),
    sha256: &[u8],
) -> anyhow::Result<()> {
    let copies: Vec<(MessageId, ChannelId)> = sqlx::query_as(
        "SELECT f.message_id, m.channel_id
           FROM message_forwards f JOIN messages m ON m.id = f.message_id
          WHERE f.origin_message_id = ? AND f.origin_content = ? AND f.origin_removed_at IS NULL
            AND m.deleted_at IS NULL
            AND NOT EXISTS (SELECT 1 FROM discord_forward_origins o WHERE o.message_id = f.message_id)",
    )
    .bind(message)
    .bind(before)
    .fetch_all(&mut **conn)
    .await?;
    for (copy, channel) in copies {
        sqlx::query(
            "INSERT INTO message_attachments
                 (message_id, sha256, position, filename, spoiler, voice_duration_ms, voice_waveform)
             SELECT ?1, sha256,
                    (SELECT COALESCE(MAX(position), -1) + 1 FROM message_attachments WHERE message_id = ?1),
                    filename, spoiler, voice_duration_ms, voice_waveform
               FROM message_attachments WHERE message_id = ?2 AND sha256 = ?3
             ON CONFLICT DO NOTHING",
        )
        .bind(copy)
        .bind(message)
        .bind(sha256)
        .execute(&mut **conn)
        .await?;
        change_forward(conn, (copy, channel), now.unwrap_or(before), now_ms()).await?;
    }
    Ok(())
}

/// The same for a message that Discord sent anew, whose files stay.
pub(super) async fn take_out_what_came(
    conn: &mut SqliteConnection,
    message: &mut PlacedMessage,
) -> anyhow::Result<()> {
    let waiting: Vec<i64> =
        sqlx::query_scalar("SELECT snowflake FROM discord_import_files WHERE message_id = ?")
            .bind(message.id)
            .fetch_all(conn)
            .await?;
    for file in message.files.iter().filter(|file| file.is_link) {
        if !waiting.contains(&to_column(file.snowflake))
            && let Some(rest) = without_file_link(&message.content, file.snowflake)
        {
            message.content = rest;
        }
    }
    Ok(())
}
