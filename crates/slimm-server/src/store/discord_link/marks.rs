// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the bot shows on Discord for everybody here together.

use std::collections::HashMap;

use crate::arrange::Arrange as _;
use crate::ids::{MessageId, UserId};
use crate::store::Store;

/// What the reactions of one message want from the bot.
#[derive(Debug, Default, PartialEq, Eq)]
pub(crate) struct Marks {
    pub put: Vec<String>,
    pub take: Vec<String>,
}

impl Store {
    /// Compares who reacted here with what the bot shows there. One that somebody there took
    /// off is not put back until nobody here means it any more.
    pub(crate) async fn discord_marks_due(&self, message: MessageId) -> anyhow::Result<Marks> {
        let wanted: Vec<String> = sqlx::query_scalar(
            "SELECT DISTINCT r.emoji FROM reactions r
              WHERE r.message_id = ?1
                AND NOT EXISTS (SELECT 1 FROM discord_link_reactors d
                                 WHERE d.message_id = r.message_id AND d.emoji = r.emoji AND d.user_id = r.user_id
                                   AND d.was_here = 0)
              ORDER BY (SELECT MIN(created_at) FROM reactions f WHERE f.message_id = ?1 AND f.emoji = r.emoji)",
        )
        .bind(message)
        .fetch_all(&self.pool)
        .await?;
        let shown: HashMap<String, String> =
            sqlx::query_as("SELECT emoji, state FROM discord_link_marks WHERE message_id = ?")
                .bind(message)
                .fetch_all(&self.pool)
                .await?
                .into_iter()
                .collect();
        let state = |emoji: &String| shown.get(emoji).map(String::as_str);
        let mut marks = Marks::default();
        for emoji in &wanted {
            if !matches!(state(emoji), Some("on" | "taken")) {
                marks.put.push(emoji.clone());
            }
        }
        for (emoji, state) in &shown {
            if !wanted.contains(emoji) && state == "taken" {
                self.forget_discord_mark(message, emoji).await?;
            } else if !wanted.contains(emoji) {
                marks.take.push(emoji.clone());
            }
        }
        marks.take.arrange();
        Ok(marks)
    }

    /// Who reacted with it here, the first one first, without those who did so on Discord.
    pub(crate) async fn reactors_for_discord(
        &self,
        message: MessageId,
        emoji: &str,
    ) -> anyhow::Result<Vec<UserId>> {
        Ok(sqlx::query_scalar(
            "SELECT r.user_id FROM reactions r
              WHERE r.message_id = ?1 AND r.emoji = ?2
                AND NOT EXISTS (SELECT 1 FROM discord_link_reactors d
                                 WHERE d.message_id = r.message_id AND d.emoji = r.emoji AND d.user_id = r.user_id
                                   AND d.was_here = 0)
              ORDER BY r.created_at",
        )
        .bind(message)
        .bind(emoji)
        .fetch_all(&self.pool)
        .await?)
    }

    /// Written before and after each request, which is safe to repeat.
    pub(crate) async fn set_discord_mark(
        &self,
        message: MessageId,
        emoji: &str,
        state: &str,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO discord_link_marks (message_id, emoji, state) SELECT id, ?2, ?3 FROM messages WHERE id = ?1
             ON CONFLICT DO UPDATE SET state = excluded.state",
        )
        .bind(message)
        .bind(emoji)
        .bind(state)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Our reaction went away there without us.
    pub(crate) async fn discord_mark_taken(
        &self,
        message: MessageId,
        emoji: &str,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_link_marks SET state = 'taken' WHERE message_id = ? AND emoji = ? AND state = 'on'",
        )
        .bind(message)
        .bind(emoji)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    pub(crate) async fn forget_discord_mark(
        &self,
        message: MessageId,
        emoji: &str,
    ) -> anyhow::Result<()> {
        sqlx::query("DELETE FROM discord_link_marks WHERE message_id = ? AND emoji = ?")
            .bind(message)
            .bind(emoji)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Whether a message is pinned here now.
    pub(crate) async fn is_pinned(&self, message: MessageId) -> anyhow::Result<bool> {
        Ok(
            sqlx::query_scalar(
                "SELECT EXISTS (SELECT 1 FROM pinned_messages WHERE message_id = ?)",
            )
            .bind(message)
            .fetch_one(&self.pool)
            .await?,
        )
    }
}
