// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Messages that launched a module's web app (decision 0149): finding the one still up, and the
//! ones that may be taken down once nobody is playing.

use sqlx::Row;

use super::Message;
use super::Store;
use crate::ids::{ChannelId, MessageId};

/// A launch message that may be removed when its app has stood empty long enough.
#[derive(Debug, Clone)]
pub struct WebAppMessage {
    pub message_id: MessageId,
    pub channel_id: ChannelId,
    pub module_id: String,
    pub created_at: i64,
}

/// The sweep's query, public to the crate's tests so a plan test reads the SQL that really runs.
///
/// Walks from the small tables (web apps, then their launch messages) and never from `messages`,
/// which `CROSS JOIN` pins; the reply check then seeks `messages_reply_to`.
#[doc(hidden)]
pub const REMOVABLE_WEB_APP_MESSAGES_SQL: &str = "SELECT m.id, m.channel_id, s.module_id, m.created_at \
     FROM module_web_apps w \
     CROSS JOIN app_surfaces s ON s.module_id = w.module_id \
     CROSS JOIN messages m ON m.id = s.message_id \
     WHERE m.deleted_at IS NULL \
       AND NOT EXISTS (SELECT 1 FROM pinned_messages p WHERE p.message_id = m.id) \
       AND NOT EXISTS (SELECT 1 FROM messages r WHERE r.reply_to_id = m.id AND r.deleted_at IS NULL) \
       AND NOT EXISTS (SELECT 1 FROM channels c WHERE c.parent_message_id = m.id)";

impl Store {
    /// The live message in `channel_id` that launched `command` of `module_id`, newest first.
    pub async fn live_app_message(
        &self,
        channel_id: ChannelId,
        module_id: &str,
        command: &str,
    ) -> anyhow::Result<Option<Message>> {
        let id: Option<MessageId> = sqlx::query_scalar(
            "SELECT s.message_id FROM app_surfaces s \
             JOIN messages m ON m.id = s.message_id \
             WHERE s.channel_id = ? AND s.module_id = ? AND s.command = ? AND m.deleted_at IS NULL \
             ORDER BY m.created_at DESC LIMIT 1",
        )
        .bind(channel_id)
        .bind(module_id)
        .bind(command)
        .fetch_optional(&self.pool)
        .await?;
        match id {
            Some(id) => self.message(id).await,
            None => Ok(None),
        }
    }

    /// Live launch messages of a module that has a web app and that nothing keeps: not pinned,
    /// not replied to, not the start of a thread. Whether anyone is playing is for the caller.
    pub async fn removable_web_app_messages(&self) -> anyhow::Result<Vec<WebAppMessage>> {
        let rows = sqlx::query(REMOVABLE_WEB_APP_MESSAGES_SQL)
            .fetch_all(&self.pool)
            .await?;
        rows.iter()
            .map(|row| {
                Ok(WebAppMessage {
                    message_id: row.try_get("id")?,
                    channel_id: row.try_get("channel_id")?,
                    module_id: row.try_get("module_id")?,
                    created_at: row.try_get("created_at")?,
                })
            })
            .collect()
    }

    /// Removes a launch message the way a member's delete does, naming nobody as the one who did it.
    pub async fn delete_web_app_message(
        &self,
        id: MessageId,
    ) -> anyhow::Result<super::MessageDeletion> {
        self.delete_message_as(id, None).await
    }
}
