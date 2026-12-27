// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The export file a copy from Slack is made of, until that copy is over.

use futures_util::{Stream, stream};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_slack_reader::{Held, TIMELESS};
use uuid::Uuid;

use super::from_column;
use crate::ids::UserId;
use crate::store::{Store, Turn, now_ms};

#[derive(Debug, Clone, sqlx::FromRow)]
pub(crate) struct Export {
    pub file_name: String,
    pub size: i64,
    pub summary: Option<String>,
}

/// How many messages are read at once for their numbers.
const NUMBERS_AT_ONCE: i64 = 2000;

impl Store {
    /// The number of every thread and message here that is from an export, deleted ones as well.
    pub(crate) fn slack_numbers(
        self,
        key: [u8; 32],
    ) -> impl Stream<Item = sqlx::Result<Vec<Held>>> + Send {
        stream::try_unfold((self, None), move |(store, after)| async move {
            let Some(after) = after else {
                let threads = store.slack_threads().await?;
                return Ok(Some((threads, (store, Some(Uuid::nil())))));
            };
            // CROSS keeps messages outside, or each page sorts them all. Small guild numbers are Slack's.
            let rows: Vec<(Uuid, i64)> = sqlx::query_as(
                "SELECT m.id, CASE WHEN d.kind IN (10, 11, 12) THEN d.parent ELSE d.snowflake END
                   FROM messages m CROSS JOIN discord_channels d ON d.channel_id = m.channel_id
                  WHERE m.id > ?1 AND d.guild_id BETWEEN 0 AND ?2
                    AND (d.parent IS NOT NULL OR d.kind NOT IN (10, 11, 12)) ORDER BY m.id LIMIT ?3",
            )
            .bind(after)
            .bind(TIMELESS as i64)
            .bind(NUMBERS_AT_ONCE)
            .fetch_all(&store.pool)
            .await?;
            let Some((last, _)) = rows.last().copied() else {
                return Ok(None);
            };
            // What was written here since has no number from Slack.
            let copied = rows.into_iter().filter_map(|(id, channel)| {
                Some(Held {
                    number: Snowflake::imported_from(id, Kind::Message, &key)?,
                    channel: from_column(channel),
                    is_thread: false,
                })
            });
            Ok(Some((copied.collect(), (store, Some(last)))))
        })
    }

    async fn slack_threads(&self) -> sqlx::Result<Vec<Held>> {
        let rows: Vec<(i64, i64)> = sqlx::query_as(
            "SELECT snowflake, parent FROM discord_channels
              WHERE kind IN (10, 11, 12) AND parent IS NOT NULL AND guild_id BETWEEN 0 AND ?",
        )
        .bind(TIMELESS as i64)
        .fetch_all(&self.pool)
        .await?;
        let held = rows.into_iter().map(|(number, channel)| Held {
            number: from_column(number),
            channel: from_column(channel),
            is_thread: true,
        });
        Ok(held.collect())
    }

    /// Begins a copy that waits for its file. `None` when another one is not over yet.
    pub(crate) async fn create_slack_import(
        &self,
        Turn { mut tx, .. }: Turn,
        by: UserId,
        (file_name, size): (&str, i64),
    ) -> anyhow::Result<Option<Uuid>> {
        let id = Uuid::now_v7();
        let made = sqlx::query(
            "INSERT INTO discord_imports (id, origin, state, started_by, created_at, updated_at)
             SELECT ?1, 'slack', 'waiting', ?2, ?3, ?3
              WHERE NOT EXISTS (SELECT 1 FROM discord_imports
                                 WHERE state IN ('waiting', 'ready', 'running', 'paused'))",
        )
        .bind(id)
        .bind(by)
        .bind(now_ms())
        .execute(&mut *tx)
        .await?;
        if made.rows_affected() == 0 {
            return Ok(None);
        }
        sqlx::query("INSERT INTO slack_exports (import_id, file_name, size) VALUES (?, ?, ?)")
            .bind(id)
            .bind(file_name)
            .bind(size)
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        Ok(Some(id))
    }

    pub(crate) async fn slack_export(&self, import: Uuid) -> anyhow::Result<Option<Export>> {
        let sql = "SELECT file_name, size, summary FROM slack_exports WHERE import_id = ?";
        Ok(sqlx::query_as(sql)
            .bind(import)
            .fetch_optional(&self.pool)
            .await?)
    }

    /// Another part arrived, so somebody still wants this copy.
    pub(crate) async fn slack_export_grew(&self, import: Uuid) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_imports SET updated_at = ? WHERE id = ? AND state = 'waiting'")
            .bind(now_ms())
            .bind(import)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    pub(crate) async fn keep_slack_summary(
        &self,
        import: Uuid,
        summary: &str,
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE slack_exports SET summary = ? WHERE import_id = ?")
            .bind(summary)
            .bind(import)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Forgets the exports of copies that are over, and says whose file is still needed.
    pub(crate) async fn settle_slack_exports(&self) -> anyhow::Result<Option<Uuid>> {
        sqlx::query(
            "DELETE FROM slack_exports WHERE import_id IN
                (SELECT id FROM discord_imports WHERE state IN ('done', 'cancelled', 'failed'))",
        )
        .execute(&self.writer)
        .await?;
        Ok(sqlx::query_scalar("SELECT import_id FROM slack_exports")
            .fetch_optional(&self.pool)
            .await?)
    }
}
