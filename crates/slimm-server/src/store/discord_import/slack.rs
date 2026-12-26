// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The export file a copy from Slack is made of, until that copy is over.

use uuid::Uuid;

use crate::ids::UserId;
use crate::store::{Store, Turn, now_ms};

#[derive(Debug, Clone, sqlx::FromRow)]
pub(crate) struct Export {
    pub file_name: String,
    pub size: i64,
    pub summary: Option<String>,
}

impl Store {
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
        // What failed keeps its address for the next export, without the key to the workspace.
        sqlx::query(
            "UPDATE discord_import_files SET address = substr(address, 1, instr(address, '?') - 1)
              WHERE address LIKE '%?%t=xoxe-%' AND NOT EXISTS (SELECT 1 FROM slack_exports)",
        )
        .execute(&self.writer)
        .await?;
        Ok(sqlx::query_scalar("SELECT import_id FROM slack_exports")
            .fetch_optional(&self.pool)
            .await?)
    }
}
