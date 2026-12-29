// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a report keeps of a message: a moderator has to be able to judge it after it is deleted.
//! The words come from `message_extra_text`, which already collects what a message says outside
//! its text; a file is kept by name, kind and size only.

use super::Store;
use crate::ids::MessageId;

impl Store {
    pub(super) async fn report_copy(
        &self,
        message: MessageId,
        content: String,
    ) -> anyhow::Result<String> {
        let mut lines = vec![content];
        let words: Vec<(String, String)> = sqlx::query_as(
            "SELECT source, text FROM message_extra_text WHERE message_id = ? ORDER BY id",
        )
        .bind(message)
        .fetch_all(&self.pool)
        .await?;
        for (source, text) in words {
            let label = match source.split(':').next() {
                Some("forward") => "forwarded",
                Some("poll") => "poll",
                Some("option") => "option",
                _ => "embed",
            };
            lines.push(format!("[{label}] {text}"));
        }
        let files: Vec<(Option<String>, String, i64)> = sqlx::query_as(
            "SELECT COALESCE(ma.filename, a.filename), a.content_type, a.size
               FROM message_attachments ma JOIN attachments a ON a.sha256 = ma.sha256
              WHERE ma.message_id = ?",
        )
        .bind(message)
        .fetch_all(&self.pool)
        .await?;
        for (name, kind, size) in files {
            let name = name.as_deref().unwrap_or("unnamed");
            lines.push(format!("[file] {name} ({kind}, {size} bytes)"));
        }
        lines.retain(|line| !line.is_empty());
        Ok(lines.join("\n"))
    }
}
