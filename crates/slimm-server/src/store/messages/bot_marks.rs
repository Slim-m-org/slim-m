// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whether messages here carry what only bots and webhooks give them.

use std::sync::atomic::{AtomicBool, Ordering};

use crate::store::Store;

/// Set once a message was found that has any.
#[derive(Default)]
pub(in crate::store) struct SeenBotMarks(AtomicBool);

impl Store {
    /// Whether any message has a layout, a webhook's picture or a command it answers, so that
    /// a server without bots looks once and not in each table. Only a yes is remembered: no
    /// write has to tell, and none can be missed.
    pub(crate) async fn has_bot_marks(&self) -> anyhow::Result<bool> {
        if self.seen_bot_marks.0.load(Ordering::Relaxed) {
            return Ok(true);
        }
        let any: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM message_layouts)
                 OR EXISTS (SELECT 1 FROM webhook_message_pictures)
                 OR EXISTS (SELECT 1 FROM message_command_causes)",
        )
        .fetch_one(&self.pool)
        .await?;
        if any {
            self.seen_bot_marks.0.store(true, Ordering::Relaxed);
        }
        Ok(any)
    }
}
