// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Changing which files a stored message has.

use std::collections::HashSet;

use super::message_ops::insert_message_op;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::attachment_access::may_link;
use crate::store::attachments::{LinkError, NewLink, link_attachment, release_files};
use crate::store::{Store, now_ms};

impl Store {
    /// Gives a message exactly these files, in this order. One it already has keeps its name and
    /// its marks; any other has to be one `author` could send, and `spoilers` is about those.
    ///
    /// Answers the ids of the files nothing holds any more, or `None` for a message that is gone.
    pub async fn replace_message_attachments(
        &self,
        message_id: MessageId,
        author: UserId,
        files: &[Vec<u8>],
        spoilers: &[Vec<u8>],
    ) -> Result<Option<Vec<String>>, LinkError> {
        // Authorized before the write lock, never inside it; see `may_link`.
        let mut allowed = HashSet::new();
        let before = linked_to(&mut *self.pool.acquire().await?, message_id).await?;
        for sha256 in files.iter().filter(|sha| !before.contains(sha)) {
            if !may_link(self, author, sha256).await? {
                return Err(LinkError::NotFound);
            }
            allowed.insert(sha256);
        }

        let mut tx = self.begin_write().await?;
        let live = sqlx::query_scalar!(
            r#"SELECT channel_id AS "channel_id!: ChannelId"
               FROM messages WHERE id = ? AND deleted_at IS NULL"#,
            message_id
        )
        .fetch_optional(&mut *tx)
        .await?;
        let Some(channel_id) = live else {
            tx.commit().await?;
            return Ok(None);
        };
        let held = linked_to(&mut tx, message_id).await?;
        for (position, sha256) in files.iter().enumerate() {
            let position = position as i64;
            if held.contains(sha256) {
                sqlx::query!(
                    "UPDATE message_attachments SET position = ?
                     WHERE message_id = ? AND sha256 = ?",
                    position,
                    message_id,
                    sha256
                )
                .execute(&mut *tx)
                .await?;
                continue;
            }
            // One that was on the message a moment ago was not checked, and may not come back.
            if !allowed.contains(sha256) {
                return Err(LinkError::NotFound);
            }
            let link = NewLink {
                message_id,
                author_id: author,
                position,
                spoiler: spoilers.contains(sha256),
                forwarded_from: None,
            };
            link_attachment(&mut tx, &link, sha256).await?;
        }
        let gone: Vec<Vec<u8>> = held
            .into_iter()
            .filter(|sha| !files.contains(sha))
            .collect();
        let freed = release_files(&mut tx, message_id, gone).await?;
        let now = now_ms();
        insert_message_op(&mut tx, channel_id, message_id, "edit", Some(author), now).await?;
        tx.commit().await?;
        Ok(Some(freed))
    }
}

async fn linked_to(
    conn: &mut sqlx::SqliteConnection,
    message_id: MessageId,
) -> Result<Vec<Vec<u8>>, sqlx::Error> {
    sqlx::query_scalar!(
        r#"SELECT sha256 AS "sha256!: Vec<u8>" FROM message_attachments WHERE message_id = ?"#,
        message_id
    )
    .fetch_all(conn)
    .await
}
