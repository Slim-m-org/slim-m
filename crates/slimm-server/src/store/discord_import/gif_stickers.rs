// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Stickers of copied messages that are gifs and could not be fetched with the other files.

use sqlx::QueryBuilder;
use uuid::Uuid;

use super::{FileRow, Origin, StoredFile};
use crate::ids::{ChannelId, MessageId};
use crate::store::message_ops::insert_message_op;
use crate::store::{DetachedForward, Store, now_ms};

/// So often one is asked for, the tries of the copy included.
const TRIES: i64 = 10;

#[derive(Debug, sqlx::FromRow)]
pub(crate) struct GifSticker {
    /// Of its row among the files of the copy.
    pub id: i64,
    message_id: MessageId,
    position: i64,
    /// The server it was copied from.
    pub guild_id: i64,
    /// Its path in Discord's file store.
    pub address: String,
    pub filename: String,
}

impl Store {
    /// The next one after the row `after`. One that was not wanted for want of room stays away.
    pub(crate) async fn lost_gif_sticker(&self, after: i64) -> anyhow::Result<Option<GifSticker>> {
        let found = sqlx::query_as(
            "SELECT f.id, f.message_id, f.position, d.guild_id, f.address, f.filename
               FROM discord_import_files f
               JOIN messages m ON m.id = f.message_id
               JOIN discord_channels d ON d.channel_id = m.channel_id
              WHERE f.id > ? AND f.problem IS NOT NULL AND f.problem != ? AND f.tries < ?
                AND f.address LIKE 'stickers/%.gif' ORDER BY f.id LIMIT 1",
        );
        let found = found.bind(after).bind(super::files::LEFT_OUT).bind(TRIES);
        Ok(found.fetch_optional(&self.pool).await?)
    }

    pub(crate) async fn lose_gif_sticker(
        &self,
        sticker: &GifSticker,
        is_gone: bool,
    ) -> anyhow::Result<()> {
        let more = if is_gone { TRIES } else { 1 };
        sqlx::query("UPDATE discord_import_files SET tries = tries + ? WHERE id = ?")
            .bind(more)
            .bind(sticker.id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Hangs its picture on the message, whose text does not name it as lost any more.
    pub(crate) async fn find_gif_sticker(
        &self,
        sticker: &GifSticker,
        file: StoredFile,
    ) -> anyhow::Result<()> {
        // Else the next copy would take this one for all files that are here.
        self.begin_counting_discord_files(sticker.guild_id).await?;
        let row = FileRow {
            id: sticker.id,
            message_id: sticker.message_id,
            position: sticker.position,
        };
        // No copy reports this, so it has no notes.
        let notes = (Uuid::nil(), &[][..]);
        self.finish_discord_files(
            sticker.guild_id,
            &[(row, file)],
            &[],
            Origin::Discord,
            notes,
        )
        .await?;
        Ok(())
    }

    /// The report of a copy that is over, with what was put right since.
    pub(crate) async fn correct_discord_report(
        &self,
        import: Uuid,
        report: &str,
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_imports SET report = ? WHERE id = ? AND report IS NOT NULL")
            .bind(report)
            .bind(import)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Those of `changed` that are in a channel apps list.
    pub(crate) async fn outside_threads(
        &self,
        changed: &[DetachedForward],
    ) -> anyhow::Result<Vec<DetachedForward>> {
        if changed.is_empty() {
            return Ok(Vec::new());
        }
        let mut query = QueryBuilder::new(
            "SELECT id FROM channels WHERE parent_message_id IS NULL AND private_under IS NULL AND id IN (",
        );
        let mut ids = query.separated(", ");
        for one in changed {
            ids.push_bind(one.channel_id);
        }
        query.push(")");
        let listed: Vec<ChannelId> = query.build_query_scalar().fetch_all(&self.pool).await?;
        let changed = changed.iter().copied();
        Ok(changed
            .filter(|one| listed.contains(&one.channel_id))
            .collect())
    }

    /// Writes down for apps that are not connected that the message has another file now.
    pub(crate) async fn tell_gif_sticker(
        &self,
        sticker: &GifSticker,
    ) -> anyhow::Result<Option<DetachedForward>> {
        let mut tx = self.begin_write().await?;
        let channel: Option<ChannelId> = sqlx::query_scalar(
            "SELECT channel_id FROM messages WHERE id = ? AND deleted_at IS NULL",
        )
        .bind(sticker.message_id)
        .fetch_optional(&mut *tx)
        .await?;
        let Some(channel_id) = channel else {
            return Ok(None);
        };
        let message_id = sticker.message_id;
        let op_seq =
            insert_message_op(&mut tx, channel_id, message_id, "edit", None, now_ms()).await?;
        tx.commit().await?;
        Ok(Some(DetachedForward {
            channel_id,
            message_id,
            op_seq,
        }))
    }
}
