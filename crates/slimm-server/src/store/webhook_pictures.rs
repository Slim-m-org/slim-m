// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The picture one post through a webhook is shown with, beside its name in
//! `webhook_message_usernames`. See `docs/decisions/0030-incoming-webhooks.md`.

use std::collections::HashMap;

use sqlx::Row;

use super::Store;
use crate::ids::MessageId;

impl Store {
    /// Keeps `url` for a message that was just sent; `http::webhook_pictures` has checked it.
    pub async fn set_webhook_message_picture(
        &self,
        message_id: MessageId,
        url: &str,
    ) -> anyhow::Result<()> {
        sqlx::query!(
            "INSERT INTO webhook_message_pictures (message_id, url) VALUES (?, ?)",
            message_id,
            url
        )
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// The picture of each of `message_ids` that has one; messages with none are absent.
    pub async fn webhook_pictures_for_messages(
        &self,
        message_ids: &[MessageId],
    ) -> anyhow::Result<HashMap<MessageId, Option<String>>> {
        if message_ids.is_empty() {
            return Ok(HashMap::new());
        }
        let mut builder = sqlx::QueryBuilder::new(
            "SELECT message_id, url FROM webhook_message_pictures WHERE message_id IN (",
        );
        let mut separated = builder.separated(", ");
        for id in message_ids {
            separated.push_bind(*id);
        }
        builder.push(")");
        let mut pictures = HashMap::new();
        for row in builder.build().fetch_all(&self.pool).await? {
            pictures.insert(row.try_get("message_id")?, Some(row.try_get("url")?));
        }
        Ok(pictures)
    }
}
