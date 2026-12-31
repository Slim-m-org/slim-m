// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which messages here Discord has not heard of yet. Triggers write the rows.
//!
//! A row can wait in three ways: for a time, which holds the rest of its line; for an
//! administrator, when too many messages were deleted; or set aside with a reason, when it did
//! not work several times. Nothing waits behind the last two.

use sqlx::Row;

use crate::ids::{ChannelId, MessageId};
use crate::store::discord_import::words;
use crate::store::{Store, now_ms};

words!(Line {
    Words = "words",
    Marks = "marks",
    Pin = "pin"
});

impl Line {
    /// Slow reactions never hold a message up.
    fn is_words(self) -> bool {
        self == Self::Words
    }
}

/// What waits for somebody and not for a time; nothing behind it waits with it.
const PARKED: i64 = i64::MAX;

/// A message that changed. `version` tells whether it changed again meanwhile.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Waiting {
    pub id: i64,
    pub message: MessageId,
    pub line: Line,
    pub version: i64,
    pub tries: i64,
    pub created_at: i64,
    /// An administrator let this delete go.
    pub is_free: bool,
    /// Its words were changed while nobody knew who read the channel.
    pub is_unsure: bool,
    /// Why it was set aside, when it was.
    pub why: Option<String>,
}

/// Something that did not get to Discord, for whoever runs the Space.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Aside {
    pub channel: ChannelId,
    pub message: MessageId,
    pub why: String,
    pub since: i64,
}

/// What waits, for the status.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub(crate) struct Backlog {
    pub messages: i64,
    pub oldest: Option<i64>,
}

impl Store {
    /// Channels in which something is due, each with whether it is about words.
    pub(crate) async fn discord_outbox_due(&self) -> anyhow::Result<Vec<(ChannelId, bool)>> {
        // A channel whose first message cannot go yet waits as a whole, or its order would change.
        Ok(sqlx::query_as(
            "SELECT channel_id, is_words FROM (
                 SELECT channel_id, line = 'words' AS is_words, not_before, MIN(id)
                   FROM discord_link_outbox WHERE not_before < ?1 AND (why IS NULL OR not_before <= ?2)
                  GROUP BY channel_id, line = 'words')
              WHERE not_before <= ?2",
        )
        .bind(PARKED)
        .bind(now_ms())
        .fetch_all(&self.pool)
        .await?)
    }

    /// The next of one line of a channel, if it is due.
    pub(crate) async fn next_for_discord(
        &self,
        channel: ChannelId,
        is_words: bool,
    ) -> anyhow::Result<Option<Waiting>> {
        let now = now_ms();
        let row = sqlx::query(
            "SELECT id, message_id, line, version, tries, created_at, not_before, is_free, unsure IS version AS is_unsure, why FROM discord_link_outbox
              WHERE channel_id = ? AND (line = 'words') = ? AND not_before < ? AND (why IS NULL OR not_before <= ?)
              ORDER BY id LIMIT 1",
        )
        .bind(channel)
        .bind(is_words)
        .bind(PARKED)
        .bind(now)
        .fetch_optional(&self.pool)
        .await?;
        let Some(row) = row else { return Ok(None) };
        let line = Line::parse(row.try_get("line")?)?;
        debug_assert_eq!(line.is_words(), is_words);
        let not_before: i64 = row.try_get("not_before")?;
        let waiting = Waiting {
            id: row.try_get("id")?,
            message: row.try_get("message_id")?,
            line,
            version: row.try_get("version")?,
            tries: row.try_get("tries")?,
            created_at: row.try_get("created_at")?,
            is_free: row.try_get("is_free")?,
            is_unsure: row.try_get("is_unsure")?,
            why: row.try_get("why")?,
        };
        Ok((not_before <= now).then_some(waiting))
    }

    /// Done, unless it changed again since it was looked at.
    pub(crate) async fn told_discord(&self, waiting: &Waiting) -> anyhow::Result<()> {
        sqlx::query("DELETE FROM discord_link_outbox WHERE id = ? AND version = ?")
            .bind(waiting.id)
            .bind(waiting.version)
            .execute(&self.writer)
            .await?;
        // What changed again is new, however often the last attempt failed.
        sqlx::query("UPDATE discord_link_outbox SET tries = 0, why = NULL WHERE id = ?")
            .bind(waiting.id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// It waits for something else, which is no failure of its own.
    pub(crate) async fn wait_for_another(
        &self,
        waiting: &Waiting,
        wait_ms: i64,
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_link_outbox SET not_before = ? WHERE id = ?")
            .bind(now_ms() + wait_ms)
            .bind(waiting.id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    pub(crate) async fn tell_discord_later(
        &self,
        waiting: &Waiting,
        wait_ms: i64,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_link_outbox SET tries = tries + 1, not_before = ? WHERE id = ?",
        )
        .bind(now_ms() + wait_ms)
        .bind(waiting.id)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// It did not work several times: it is tried again after `wait_ms`, and what is behind it
    /// goes on.
    pub(crate) async fn set_aside_for_discord(
        &self,
        waiting: &Waiting,
        (why, wait_ms): (&str, i64),
    ) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_link_outbox SET tries = tries + 1, not_before = ?, why = ? WHERE id = ? AND version = ?",
        )
        .bind(now_ms() + wait_ms)
        .bind(why)
        .bind(waiting.id)
        .bind(waiting.version)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// How much is set aside, and the newest of it.
    pub(crate) async fn set_aside(&self, most: i64) -> anyhow::Result<(i64, Vec<Aside>)> {
        let count =
            sqlx::query_scalar("SELECT COUNT(*) FROM discord_link_outbox WHERE why IS NOT NULL")
                .fetch_one(&self.pool)
                .await?;
        type Row = (ChannelId, MessageId, String, i64);
        let rows: Vec<Row> = sqlx::query_as(
            "SELECT channel_id, message_id, why, created_at FROM discord_link_outbox
              WHERE why IS NOT NULL ORDER BY id DESC LIMIT ?",
        )
        .bind(most)
        .fetch_all(&self.pool)
        .await?;
        let aside = |(channel, message, why, since)| Aside {
            channel,
            message,
            why,
            since,
        };
        Ok((count, rows.into_iter().map(aside).collect()))
    }

    /// A few of what is set aside are tried again at once, those that waited longest first:
    /// a right that was missing may be there now.
    pub(crate) async fn hurry_set_aside(&self, most: i64) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_link_outbox SET not_before = 0
              WHERE id IN (SELECT id FROM discord_link_outbox WHERE why IS NOT NULL AND not_before > 0
                            ORDER BY not_before LIMIT ?)",
        )
        .bind(most)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// An administrator gives up what was set aside of a message. When Discord never got the
    /// message, it does not get it later either. False when nothing of it was set aside.
    pub(crate) async fn dismiss_set_aside(&self, message: MessageId) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        let lines: Vec<String> = sqlx::query_scalar(
            "DELETE FROM discord_link_outbox WHERE message_id = ? AND why IS NOT NULL RETURNING line",
        )
        .bind(message)
        .fetch_all(&mut *tx)
        .await?;
        let is_new: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM messages WHERE id = ?1 AND deleted_at IS NULL)
                AND NOT EXISTS (SELECT 1 FROM discord_link_messages WHERE message_id = ?1 AND state = 'sent')",
        )
        .bind(message)
        .fetch_one(&mut *tx)
        .await?;
        if is_new && lines.iter().any(|line| line == Line::Words.as_str()) {
            sqlx::query(
                "INSERT INTO discord_link_messages (message_id, part, place, webhook, state, at)
                 VALUES (?, 0, 0, 0, 'skipped', ?) ON CONFLICT DO UPDATE SET state = 'skipped', mark = NULL",
            )
            .bind(message)
            .bind(now_ms())
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// Looks at a message again although nobody changed it.
    pub(crate) async fn tell_discord(
        &self,
        message: MessageId,
        line: Line,
        is_free: bool,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO discord_link_outbox (message_id, line, channel_id, is_free)
             SELECT m.id, ?2, m.channel_id, ?3 FROM messages m
               JOIN discord_link_channels c ON c.channel_id = m.channel_id WHERE m.id = ?1
             ON CONFLICT DO UPDATE SET version = version + 1, not_before = 0, is_free = MAX(is_free, excluded.is_free)",
        )
        .bind(message)
        .bind(line.as_str())
        .bind(is_free)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// A delete that an administrator has to let go.
    pub(crate) async fn park_for_discord(&self, waiting: &Waiting) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_link_outbox SET not_before = ? WHERE id = ? AND version = ?")
            .bind(PARKED)
            .bind(waiting.id)
            .bind(waiting.version)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Nothing is held back any more.
    pub(crate) async fn unpark_for_discord(&self) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_link_outbox SET not_before = 0 WHERE not_before = ?")
            .bind(PARKED)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Whether something of a message is still to go: `Some(true)` when it is set aside, which
    /// can take long.
    pub(crate) async fn is_waiting_for_discord(
        &self,
        message: MessageId,
        line: Line,
    ) -> anyhow::Result<Option<bool>> {
        Ok(sqlx::query_scalar(
            "SELECT why IS NOT NULL FROM discord_link_outbox WHERE message_id = ? AND line = ?",
        )
        .bind(message)
        .bind(line.as_str())
        .fetch_optional(&self.pool)
        .await?)
    }

    pub(crate) async fn discord_backlog(&self) -> anyhow::Result<Backlog> {
        let (messages, oldest) = sqlx::query_as(
            "SELECT COUNT(*), MIN(created_at) FROM discord_link_outbox WHERE line = 'words' AND not_before < ? AND why IS NULL",
        )
        .bind(PARKED)
        .fetch_one(&self.pool)
        .await?;
        Ok(Backlog { messages, oldest })
    }
}
