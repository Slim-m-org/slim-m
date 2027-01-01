// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Gifs that copied messages had as links.

use uuid::Uuid;

use super::files::{OpenFile, open_file};
use super::pages::WantedFile;
use super::parts::insert_wanted;
use super::to_column;
use crate::store::Store;

/// A message that was copied without a file Discord showed on it.
#[derive(sqlx::FromRow)]
pub(crate) struct EarlierMessage {
    pub id: Uuid,
    /// Its channel on Discord.
    pub channel: i64,
    /// What it says, or what the forwarded message says.
    pub text: String,
    /// What was kept of it, as JSON.
    pub extras: String,
    /// The first free place among its files.
    pub position: i64,
}

impl Store {
    /// Gifs that still have to be fetched, oldest wish first.
    pub(crate) async fn open_discord_gifs(&self, limit: i64) -> anyhow::Result<Vec<OpenFile>> {
        let rows = sqlx::query(
            "SELECT id, message_id, snowflake, channel, address, filename, tries, position, size, gif_link, gif_elsewhere, is_link
               FROM discord_import_files WHERE gif_link IS NOT NULL AND problem IS NULL
              ORDER BY id LIMIT ?",
        )
        .bind(limit)
        .fetch_all(&self.pool)
        .await?;
        rows.iter().map(open_file).collect()
    }

    /// Messages of one server that had a gif on Discord and have none here. One that was edited
    /// here, or whose previews somebody took off, says something else now.
    pub(crate) async fn discord_messages_without_their_gifs(
        &self,
        guild: i64,
        after: Option<Uuid>,
        limit: i64,
    ) -> anyhow::Result<Vec<EarlierMessage>> {
        Ok(sqlx::query_as(
            "SELECT m.id, c.snowflake AS channel, COALESCE(f.origin_content, m.content) AS text, e.body AS extras,
                    1 + MAX(COALESCE((SELECT MAX(position) FROM message_attachments a WHERE a.message_id = m.id), -1),
                            COALESCE((SELECT MAX(position) FROM discord_import_files w WHERE w.message_id = m.id), -1))
                        AS position
               FROM imported_message_extras e
               CROSS JOIN messages m ON m.id = e.message_id
               CROSS JOIN discord_channels c ON c.channel_id = m.channel_id
               LEFT JOIN message_forwards f ON f.message_id = m.id
              WHERE e.message_id > COALESCE(?1, x'') AND instr(e.body, '\"gifv\"') > 0
                AND c.guild_id = ?2 AND m.deleted_at IS NULL
                AND NOT EXISTS (SELECT 1 FROM message_attachments a WHERE a.message_id = m.id AND a.gif_link IS NOT NULL)
                AND NOT EXISTS (SELECT 1 FROM discord_import_files w WHERE w.message_id = m.id AND w.gif_link IS NOT NULL)
                AND NOT EXISTS (SELECT 1 FROM message_edits x WHERE x.message_id = m.id)
                AND NOT EXISTS (SELECT 1 FROM message_link_preview_suppressions s WHERE s.message_id = m.id)
              ORDER BY e.message_id LIMIT ?3",
        )
        .bind(after)
        .bind(guild)
        .bind(limit)
        .fetch_all(&self.pool)
        .await?)
    }

    /// Has these files fetched, and hung on their messages behind the files those have. What a
    /// message has already, or waits for, is not asked for again.
    pub(crate) async fn want_earlier_files(
        &self,
        messages: &[(&EarlierMessage, Vec<WantedFile>)],
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        for (message, files) in messages {
            let has: Vec<i64> = sqlx::query_scalar(
                "SELECT snowflake FROM discord_import_files WHERE message_id = ?1
                 UNION SELECT k.snowflake FROM message_attachments a
                         JOIN copied_files k ON k.sha256 = a.sha256 WHERE a.message_id = ?1",
            )
            .bind(message.id)
            .fetch_all(&mut *tx)
            .await?;
            let new = files
                .iter()
                .filter(|file| !has.contains(&to_column(file.snowflake)));
            let rows: Vec<_> = (message.position..)
                .zip(new)
                .map(|(position, file)| (message.id, position, file))
                .collect();
            insert_wanted(&mut tx, message.channel, &rows).await?;
        }
        tx.commit().await?;
        Ok(())
    }
}
