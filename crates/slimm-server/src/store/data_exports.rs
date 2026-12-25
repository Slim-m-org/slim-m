// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Export jobs: one row per requested archive, from queued to expired.
//! The row is the job's status and the only record of the archive, whose file under the media root is named after the row id.

use sqlx::sqlite::SqliteRow;
use sqlx::{AssertSqlSafe, Row};

use super::{Store, now_ms};
use crate::ids::{ExportId, UserId};

/// How long a finished archive can be downloaded before it is deleted.
pub const EXPORT_RETENTION_MS: i64 = 24 * 60 * 60 * 1000;
/// The shortest gap between two exports of one kind by one account.
const EXPORT_COOLDOWN_MS: i64 = 10 * 60 * 1000;
/// Stored on a job a restart put back in the queue, so a second interruption can be told apart.
const EXPORT_RESUMED_MARK: &str = "resumed after a restart";
/// A queued or running row older than this is dead, whatever its status says.
const EXPORT_STALE_MS: i64 = 6 * 60 * 60 * 1000;
/// How long an expired or failed row stays listed before it is deleted.
const EXPORT_ROW_KEEP_MS: i64 = 7 * 24 * 60 * 60 * 1000;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ExportKind {
    Member,
    Space,
}

impl ExportKind {
    pub fn as_str(self) -> &'static str {
        match self {
            ExportKind::Member => "member",
            ExportKind::Space => "space",
        }
    }

    fn parse(value: &str) -> Self {
        if value == "space" {
            ExportKind::Space
        } else {
            ExportKind::Member
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ExportStatus {
    Queued,
    Running,
    Ready,
    Failed,
    Expired,
}

impl ExportStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            ExportStatus::Queued => "queued",
            ExportStatus::Running => "running",
            ExportStatus::Ready => "ready",
            ExportStatus::Failed => "failed",
            ExportStatus::Expired => "expired",
        }
    }

    fn parse(value: &str) -> Self {
        match value {
            "running" => ExportStatus::Running,
            "ready" => ExportStatus::Ready,
            "failed" => ExportStatus::Failed,
            "expired" => ExportStatus::Expired,
            _ => ExportStatus::Queued,
        }
    }
}

#[derive(Debug, Clone)]
pub struct DataExport {
    pub id: ExportId,
    pub user_id: UserId,
    pub kind: ExportKind,
    pub status: ExportStatus,
    pub processed: i64,
    pub total: i64,
    pub size_bytes: Option<i64>,
    pub error: Option<String>,
    pub created_at: i64,
    pub finished_at: Option<i64>,
    pub expires_at: Option<i64>,
}

impl DataExport {
    fn from_row(row: &SqliteRow) -> Self {
        Self {
            id: row.get("id"),
            user_id: row.get("user_id"),
            kind: ExportKind::parse(row.get("kind")),
            status: ExportStatus::parse(row.get("status")),
            processed: row.get("processed"),
            total: row.get("total"),
            size_bytes: row.get("size_bytes"),
            error: row.get("error"),
            created_at: row.get("created_at"),
            finished_at: row.get("finished_at"),
            expires_at: row.get("expires_at"),
        }
    }

    /// Whether the archive can still be downloaded at `now`.
    pub fn is_downloadable(&self, now: i64) -> bool {
        self.status == ExportStatus::Ready && self.expires_at.is_some_and(|at| at > now)
    }
}

/// Why a job was not started.
#[derive(Debug)]
pub enum CreateExportError {
    /// One of this kind is already queued or running for the account.
    Busy,
    /// The last one started less than the cooldown ago; carries the seconds left.
    TooSoon(u64),
    Internal(anyhow::Error),
}

impl From<sqlx::Error> for CreateExportError {
    fn from(err: sqlx::Error) -> Self {
        CreateExportError::Internal(err.into())
    }
}

const COLUMNS: &str = "id, user_id, kind, status, processed, total, size_bytes, error, \
                       created_at, finished_at, expires_at";

impl Store {
    /// Queues a job unless one of this kind is live or too recent.
    pub async fn create_data_export(
        &self,
        user_id: UserId,
        kind: ExportKind,
    ) -> Result<DataExport, CreateExportError> {
        let now = now_ms();
        let mut tx = self.begin_write().await?;
        let latest = sqlx::query(
            "SELECT status, created_at FROM data_exports
             WHERE user_id = ? AND kind = ?
             ORDER BY created_at DESC LIMIT 1",
        )
        .bind(user_id)
        .bind(kind.as_str())
        .fetch_optional(&mut *tx)
        .await?;
        if let Some(row) = latest {
            let status = ExportStatus::parse(row.get("status"));
            let created_at: i64 = row.get("created_at");
            let live = now - created_at < EXPORT_STALE_MS;
            if live && matches!(status, ExportStatus::Queued | ExportStatus::Running) {
                return Err(CreateExportError::Busy);
            }
            let wait = created_at + EXPORT_COOLDOWN_MS - now;
            if wait > 0 {
                return Err(CreateExportError::TooSoon(
                    wait.unsigned_abs().div_ceil(1000),
                ));
            }
        }
        let id = ExportId::generate();
        sqlx::query(
            "INSERT INTO data_exports (id, user_id, kind, status, created_at)
             VALUES (?, ?, ?, 'queued', ?)",
        )
        .bind(id)
        .bind(user_id)
        .bind(kind.as_str())
        .bind(now)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(DataExport {
            id,
            user_id,
            kind,
            status: ExportStatus::Queued,
            processed: 0,
            total: 0,
            size_bytes: None,
            error: None,
            created_at: now,
            finished_at: None,
            expires_at: None,
        })
    }

    pub async fn data_export(&self, id: ExportId) -> anyhow::Result<Option<DataExport>> {
        let row = sqlx::query(AssertSqlSafe(format!(
            "SELECT {COLUMNS} FROM data_exports WHERE id = ? AND dismissed = 0"
        )))
        .bind(id)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.as_ref().map(DataExport::from_row))
    }

    /// The account's own jobs, newest first.
    pub async fn data_exports_for(
        &self,
        user_id: UserId,
        limit: i64,
    ) -> anyhow::Result<Vec<DataExport>> {
        let rows = sqlx::query(AssertSqlSafe(format!(
            "SELECT {COLUMNS} FROM data_exports WHERE user_id = ? AND dismissed = 0
             ORDER BY created_at DESC LIMIT ?"
        )))
        .bind(user_id)
        .bind(limit)
        .fetch_all(&self.pool)
        .await?;
        Ok(rows.iter().map(DataExport::from_row).collect())
    }

    /// Claims a queued job; false means it was cancelled or already taken.
    pub async fn mark_export_running(&self, id: ExportId) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE data_exports SET status = 'running' WHERE id = ? AND status = 'queued'",
        )
        .bind(id)
        .execute(&self.writer)
        .await?;
        Ok(done.rows_affected() == 1)
    }

    /// Records progress; false means the row is gone (the account was deleted).
    pub async fn set_export_progress(
        &self,
        id: ExportId,
        processed: i64,
        total: i64,
    ) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE data_exports SET processed = ?, total = ? WHERE id = ? AND status = 'running'",
        )
        .bind(processed)
        .bind(total)
        .bind(id)
        .execute(&self.writer)
        .await?;
        Ok(done.rows_affected() == 1)
    }

    /// Finishes a running job. An account keeps one ready archive per kind, so
    /// the older ones are expired and their ids returned for the caller to
    /// delete; `None` means the job was cancelled meanwhile.
    pub async fn mark_export_ready(
        &self,
        id: ExportId,
        size_bytes: i64,
    ) -> anyhow::Result<Option<Vec<ExportId>>> {
        let now = now_ms();
        let mut tx = self.begin_write().await?;
        let done = sqlx::query(
            "UPDATE data_exports
             SET status = 'ready', size_bytes = ?, finished_at = ?, expires_at = ?,
                 processed = total, error = NULL
             WHERE id = ? AND status = 'running'",
        )
        .bind(size_bytes)
        .bind(now)
        .bind(now + EXPORT_RETENTION_MS)
        .bind(id)
        .execute(&mut *tx)
        .await?;
        if done.rows_affected() != 1 {
            return Ok(None);
        }
        let replaced = sqlx::query(
            "UPDATE data_exports SET status = 'expired', expires_at = ?1
             WHERE status = 'ready' AND id <> ?2
               AND (user_id, kind) = (SELECT user_id, kind FROM data_exports WHERE id = ?2)
             RETURNING id",
        )
        .bind(now)
        .bind(id)
        .fetch_all(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(Some(replaced.iter().map(|row| row.get("id")).collect()))
    }

    pub async fn mark_export_failed(&self, id: ExportId, reason: &str) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE data_exports SET status = 'failed', error = ?, finished_at = ?
             WHERE id = ? AND status IN ('queued', 'running')",
        )
        .bind(reason)
        .bind(now_ms())
        .bind(id)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Hides the export and ends it, keeping the row so the cooldown still
    /// counts it; the caller deletes the file.
    pub async fn delete_data_export(&self, id: ExportId) -> anyhow::Result<()> {
        let now = now_ms();
        sqlx::query(
            "UPDATE data_exports SET dismissed = 1, finished_at = COALESCE(finished_at, ?),
                 error = CASE WHEN status IN ('queued', 'running') THEN 'cancelled' ELSE error END,
                 status = CASE status WHEN 'ready' THEN 'expired'
                                      WHEN 'queued' THEN 'failed'
                                      WHEN 'running' THEN 'failed' ELSE status END
             WHERE id = ?",
        )
        .bind(now)
        .bind(id)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Puts jobs a restart interrupted back in the queue and returns every queued job to run again.
    ///
    /// A job already resumed once that is running again was cut short twice, so it fails instead of
    /// crash-looping the deployment; one past the staleness window is left for the expiry sweep.
    pub async fn requeue_interrupted_exports(&self) -> anyhow::Result<Vec<DataExport>> {
        let now = now_ms();
        sqlx::query(
            "UPDATE data_exports SET status = 'failed', finished_at = ?, error = ?
             WHERE status = 'running' AND error = ?",
        )
        .bind(now)
        .bind("the export was interrupted twice")
        .bind(EXPORT_RESUMED_MARK)
        .execute(&self.writer)
        .await?;
        sqlx::query(
            "UPDATE data_exports SET status = 'queued', error = ?
             WHERE status = 'running' AND created_at > ? - ?",
        )
        .bind(EXPORT_RESUMED_MARK)
        .bind(now)
        .bind(EXPORT_STALE_MS)
        .execute(&self.writer)
        .await?;
        let rows = sqlx::query(
            "SELECT * FROM data_exports WHERE status = 'queued' AND created_at > ? - ?
             ORDER BY created_at, id",
        )
        .bind(now)
        .bind(EXPORT_STALE_MS)
        .fetch_all(&self.pool)
        .await?;
        Ok(rows.iter().map(DataExport::from_row).collect())
    }

    /// Marks ready archives past their expiry and returns their ids, so the
    /// caller deletes the files; also drops rows nobody needs to see any more.
    pub async fn expire_data_exports(&self, now: i64) -> anyhow::Result<Vec<ExportId>> {
        let rows = sqlx::query(
            "UPDATE data_exports SET status = 'expired'
             WHERE status = 'ready' AND expires_at <= ? RETURNING id",
        )
        .bind(now)
        .fetch_all(&self.writer)
        .await?;
        sqlx::query(
            "UPDATE data_exports SET status = 'failed', finished_at = ?1,
                 error = 'the export did not finish'
             WHERE status IN ('queued', 'running') AND created_at <= ?1 - ?2",
        )
        .bind(now)
        .bind(EXPORT_STALE_MS)
        .execute(&self.writer)
        .await?;
        sqlx::query(
            "DELETE FROM data_exports
             WHERE status IN ('expired', 'failed') AND finished_at <= ?",
        )
        .bind(now - EXPORT_ROW_KEEP_MS)
        .execute(&self.writer)
        .await?;
        Ok(rows.iter().map(|row| row.get("id")).collect())
    }

    /// Whether a row still wants the file named `id` (queued, running or ready).
    pub async fn export_file_is_wanted(&self, id: ExportId) -> anyhow::Result<bool> {
        let row = sqlx::query(
            "SELECT 1 FROM data_exports WHERE id = ? AND status IN ('queued', 'running', 'ready')",
        )
        .bind(id)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.is_some())
    }
}
