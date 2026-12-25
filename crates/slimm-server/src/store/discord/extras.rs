// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The parts of a bot's message that only the Discord-compatible API understands.

use std::collections::HashMap;

use crate::ids::MessageId;
use crate::store::{MAX_IDS_PER_QUERY, Store, now_ms};

/// How long extras may wait for a message that was then never sent.
pub(super) const UNSENT_AFTER_MS: i64 = 60 * 60 * 1000;

impl Store {
    /// Stores or replaces what belongs to `message_id`; `None` drops it.
    pub async fn set_discord_extras(
        &self,
        message_id: MessageId,
        body: Option<&str>,
    ) -> anyhow::Result<()> {
        let Some(body) = body else {
            sqlx::query("DELETE FROM discord_message_extras WHERE message_id = ?")
                .bind(message_id)
                .execute(&self.writer)
                .await?;
            return Ok(());
        };
        sqlx::query(
            "INSERT INTO discord_message_extras (message_id, body, created_at) VALUES (?, ?, ?)
             ON CONFLICT(message_id) DO UPDATE SET body = excluded.body",
        )
        .bind(message_id)
        .bind(body)
        .bind(now_ms())
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    pub async fn discord_extras_for(
        &self,
        ids: &[MessageId],
    ) -> anyhow::Result<HashMap<MessageId, String>> {
        let mut found = HashMap::new();
        for chunk in ids.chunks(MAX_IDS_PER_QUERY) {
            let mut query = sqlx::QueryBuilder::new(
                "SELECT message_id, body FROM discord_message_extras WHERE message_id IN (",
            );
            let mut list = query.separated(", ");
            for id in chunk {
                list.push_bind(*id);
            }
            query.push(")");
            let rows: Vec<(MessageId, String)> =
                query.build_query_as().fetch_all(&self.pool).await?;
            found.extend(rows);
        }
        Ok(found)
    }

    /// Drops extras whose message never came to be, for instance because the send was refused.
    pub async fn sweep_discord_extras(&self) -> anyhow::Result<u64> {
        let gone = sqlx::query(
            "DELETE FROM discord_message_extras WHERE created_at < ?
             AND NOT EXISTS (SELECT 1 FROM messages WHERE id = message_id)",
        )
        .bind(now_ms() - UNSENT_AFTER_MS)
        .execute(&self.writer)
        .await?;
        Ok(gone.rows_affected())
    }
}
