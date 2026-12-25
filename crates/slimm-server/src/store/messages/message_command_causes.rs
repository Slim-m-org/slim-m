// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which command a bot's message answers and who ran it, for the line above it.

use std::collections::HashMap;

use sqlx::Row;

use crate::ids::{MessageId, UserId};
use crate::store::{MAX_IDS_PER_QUERY, Store};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CommandCause {
    pub name: String,
    /// `chat`, `user` or `message`: how the command is reached.
    pub kind: String,
    pub user_id: UserId,
    pub display_name: String,
}

impl Store {
    /// Records that `message_id` answers a command `user_id` ran. Written once, with the message.
    pub async fn set_command_cause(
        &self,
        message_id: MessageId,
        user_id: UserId,
        (name, kind): (&str, &str),
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT OR IGNORE INTO message_command_causes (message_id, user_id, name, kind)
             VALUES (?, ?, ?, ?)",
        )
        .bind(message_id)
        .bind(user_id)
        .bind(name)
        .bind(kind)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// The command behind each of `message_ids` that has one, but not one of a deleted account.
    pub async fn command_causes_for_messages(
        &self,
        message_ids: &[MessageId],
    ) -> anyhow::Result<HashMap<MessageId, CommandCause>> {
        let mut causes = HashMap::new();
        for chunk in message_ids.chunks(MAX_IDS_PER_QUERY) {
            let mut builder = sqlx::QueryBuilder::new(
                "SELECT c.message_id, c.name, c.kind, c.user_id, u.display_name
                 FROM message_command_causes c JOIN users u ON u.id = c.user_id
                 WHERE u.deleted_at IS NULL AND c.message_id IN (",
            );
            let mut separated = builder.separated(", ");
            for id in chunk {
                separated.push_bind(*id);
            }
            builder.push(")");
            for row in builder.build().fetch_all(&self.pool).await? {
                let cause = CommandCause {
                    name: row.try_get("name")?,
                    kind: row.try_get("kind")?,
                    user_id: row.try_get("user_id")?,
                    display_name: row.try_get("display_name")?,
                };
                causes.insert(row.try_get("message_id")?, cause);
            }
        }
        Ok(causes)
    }
}
