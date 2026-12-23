// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's message as a layout: a side table like [`super::message_components`].

use std::collections::HashMap;

use sqlx::Row;

use crate::components::layout::Piece;
use crate::ids::MessageId;
use crate::store::{MAX_IDS_PER_QUERY, Store};

impl Store {
    /// Replaces the message's layout whole; `None` makes it an ordinary message.
    pub async fn set_message_layout(
        &self,
        message_id: MessageId,
        layout: Option<&[Piece]>,
    ) -> anyhow::Result<()> {
        let Some(layout) = layout else {
            sqlx::query("DELETE FROM message_layouts WHERE message_id = ?")
                .bind(message_id)
                .execute(&self.pool)
                .await?;
            return Ok(());
        };
        sqlx::query(
            "INSERT INTO message_layouts (message_id, layout) VALUES (?, ?)
             ON CONFLICT(message_id) DO UPDATE SET layout = excluded.layout",
        )
        .bind(message_id)
        .bind(serde_json::to_string(layout)?)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    /// Of the message's files that a new layout places, hides the `covered` and shows the rest.
    pub async fn set_attachment_spoilers(
        &self,
        message_id: MessageId,
        placed: &[&str],
        covered: &[String],
    ) -> anyhow::Result<()> {
        if placed.is_empty() {
            return Ok(());
        }
        let mut tx = self.begin_write().await?;
        for id in placed {
            sqlx::query(
                "UPDATE message_attachments SET spoiler = ? WHERE message_id = ? AND sha256 = ?",
            )
            .bind(covered.iter().any(|one| one == id))
            .bind(message_id)
            .bind(crate::media::from_hex(id))
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// The layout of each of `message_ids` that has one.
    pub async fn layouts_for_messages(
        &self,
        message_ids: &[MessageId],
    ) -> anyhow::Result<HashMap<MessageId, Vec<Piece>>> {
        let mut layouts = HashMap::new();
        for chunk in message_ids.chunks(MAX_IDS_PER_QUERY) {
            let mut builder = sqlx::QueryBuilder::new(
                "SELECT message_id, layout FROM message_layouts WHERE message_id IN (",
            );
            let mut separated = builder.separated(", ");
            for id in chunk {
                separated.push_bind(*id);
            }
            builder.push(")");
            for row in builder.build().fetch_all(&self.pool).await? {
                let json: String = row.try_get("layout")?;
                layouts.insert(row.try_get("message_id")?, serde_json::from_str(&json)?);
            }
        }
        Ok(layouts)
    }

    pub async fn layout_of_message(
        &self,
        message_id: MessageId,
    ) -> anyhow::Result<Option<Vec<Piece>>> {
        Ok(self
            .layouts_for_messages(&[message_id])
            .await?
            .remove(&message_id))
    }
}
