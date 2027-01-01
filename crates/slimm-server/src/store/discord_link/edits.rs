// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What was changed on Discord about a message that is here.

use crate::ids::{ChannelId, MessageId};
use crate::store::attachments::release_attachment;
use crate::store::discord_import::{PlacedMessage, as_written_here, insert_cards, to_column};
use crate::store::message_ops::insert_message_op;
use crate::store::{Store, now_ms};

pub(crate) struct Edited {
    /// The place of the change among all changes of the channel.
    pub seq: i64,
    /// The files that were taken off, when there were any; the ids of those nothing else has.
    pub freed: Option<Vec<String>>,
}

impl Store {
    /// New words and cards of a message, written by nobody here. The number of the change, or
    /// `None` when everything was like that already.
    pub(crate) async fn edit_from_discord(
        &self,
        key: &[u8; 32],
        channel: ChannelId,
        message: &PlacedMessage,
    ) -> anyhow::Result<Option<Edited>> {
        let mut tx = self.begin_write().await?;
        let message = &as_written_here(&mut tx, key, message).await?;
        let done = sqlx::query(
            "UPDATE messages SET content = ?1, edited_at = COALESCE(?2, edited_at)
              WHERE id = ?3 AND deleted_at IS NULL AND COALESCE(edited_at, 0) <= COALESCE(?2, 0)
                AND (content != ?1 OR COALESCE(edited_at, 0) < COALESCE(?2, 0))",
        )
        .bind(&message.content)
        .bind(message.edited_at)
        .bind(message.id)
        .execute(&mut *tx)
        .await?;
        if done.rows_affected() == 0 {
            return Ok(None);
        }
        for table in ["message_embed_fields", "message_embeds"] {
            let sql = format!("DELETE FROM {table} WHERE message_id = ?");
            sqlx::query(sqlx::AssertSqlSafe(sql))
                .bind(message.id)
                .execute(&mut *tx)
                .await?;
        }
        insert_cards(&mut tx, &[message]).await?;
        let freed = drop_files(&mut tx, message).await?;
        let id = MessageId(message.id);
        let seq = insert_message_op(&mut tx, channel, id, "edit", None, now_ms()).await?;
        tx.commit().await?;
        Ok(Some(Edited { seq, freed }))
    }

    /// An app may have read the message long before its file came.
    pub(crate) async fn file_came_from_discord(&self, message: MessageId) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        let channel: Option<ChannelId> = sqlx::query_scalar(
            "SELECT channel_id FROM messages WHERE id = ? AND deleted_at IS NULL",
        )
        .bind(message)
        .fetch_optional(&mut *tx)
        .await?;
        if let Some(channel) = channel {
            insert_message_op(&mut tx, channel, message, "edit", None, now_ms()).await?;
            tx.commit().await?;
        }
        Ok(())
    }
}

/// Takes off the files the message does not have there any more. A file here may be smaller than
/// there, so it is known by what it came as, and only else by its name and size.
async fn drop_files(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    message: &PlacedMessage,
) -> anyhow::Result<Option<Vec<String>>> {
    let waiting: Vec<(i64, i64)> =
        sqlx::query_as("SELECT id, snowflake FROM discord_import_files WHERE message_id = ?")
            .bind(message.id)
            .fetch_all(&mut **tx)
            .await?;
    let wanted: Vec<i64> = message
        .files
        .iter()
        .map(|f| to_column(f.snowflake))
        .collect();
    for (id, _) in waiting.iter().filter(|(_, there)| !wanted.contains(there)) {
        sqlx::query("DELETE FROM discord_import_files WHERE id = ?")
            .bind(id)
            .execute(&mut **tx)
            .await?;
    }
    let here: Vec<(Vec<u8>, String, i64, Option<String>)> = sqlx::query_as(
        "SELECT m.sha256, m.filename, MAX(a.size, a.full_size), m.gif_link
           FROM message_attachments m JOIN attachments a ON a.sha256 = m.sha256
          WHERE m.message_id = ? ORDER BY m.position",
    )
    .bind(message.id)
    .fetch_all(&mut **tx)
    .await?;
    let mut left: Vec<_> = message.files.iter().collect();
    let mut freed = None;
    for (sha256, filename, size, gif_link) in &here {
        let came_as: Vec<i64> =
            sqlx::query_scalar("SELECT snowflake FROM copied_files WHERE sha256 = ?")
                .bind(sha256)
                .fetch_all(&mut **tx)
                .await?;
        let at = left.iter().position(|file| {
            let is_gif =
                gif_link.is_some() && file.gif.as_ref().map(|gif| &gif.link) == gif_link.as_ref();
            // Discord does not say how large a sticker is.
            let is_named = file.filename == *filename && (file.size == *size || file.size <= 0);
            is_gif || came_as.contains(&to_column(file.snowflake)) || is_named
        });
        match at {
            Some(at) => {
                left.remove(at);
            }
            None => {
                let id = MessageId(message.id);
                let gone = release_attachment(tx, id, sha256).await?;
                freed.get_or_insert_with(Vec::new).extend(gone);
            }
        }
    }
    Ok(freed)
}
