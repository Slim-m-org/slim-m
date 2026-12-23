// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The parts of a channel that only the Discord-compatible API understands. Those of a thread
//! are kept under the message it hangs off.

use super::extras::UNSENT_AFTER_MS;
use crate::ids::ChannelId;
use crate::store::{Store, now_ms};

/// Stores or replaces what belongs to `channel`; `None` drops it.
pub(in crate::store) async fn write(
    conn: &mut sqlx::SqliteConnection,
    channel: ChannelId,
    body: Option<&str>,
) -> Result<(), sqlx::Error> {
    let query = match body {
        None => {
            sqlx::query("DELETE FROM discord_channel_extras WHERE channel_id = ?").bind(channel)
        }
        Some(body) => sqlx::query(
            "INSERT INTO discord_channel_extras (channel_id, body, created_at) VALUES (?, ?, ?)
             ON CONFLICT(channel_id) DO UPDATE SET body = excluded.body",
        )
        .bind(channel)
        .bind(body)
        .bind(now_ms()),
    };
    query.execute(conn).await.map(drop)
}

impl Store {
    /// As [`write`]. What says that a thread is put away goes through [`Store::set_thread_extras`].
    pub async fn set_discord_channel_extras(
        &self,
        channel: ChannelId,
        body: Option<&str>,
    ) -> anyhow::Result<()> {
        let mut conn = self.pool.acquire().await?;
        Ok(write(&mut conn, channel, body).await?)
    }

    pub async fn discord_channel_extras(
        &self,
        channel: ChannelId,
    ) -> anyhow::Result<Option<String>> {
        let body =
            sqlx::query_scalar("SELECT body FROM discord_channel_extras WHERE channel_id = ?");
        Ok(body.bind(channel).fetch_optional(&self.pool).await?)
    }

    /// Drops extras whose channel never came to be or was deleted.
    pub async fn sweep_discord_channel_extras(&self) -> anyhow::Result<u64> {
        let gone = sqlx::query(
            "DELETE FROM discord_channel_extras WHERE created_at < ? AND NOT EXISTS
             (SELECT 1 FROM channels WHERE id = channel_id AND deleted_at IS NULL)
             AND NOT EXISTS (SELECT 1 FROM channels
                 WHERE parent_message_id = channel_id AND deleted_at IS NULL)",
        )
        .bind(now_ms() - UNSENT_AFTER_MS)
        .execute(&self.pool)
        .await?;
        Ok(gone.rows_affected())
    }
}
