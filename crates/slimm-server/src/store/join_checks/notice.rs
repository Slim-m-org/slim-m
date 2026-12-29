// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! When those who let people in are told that somebody waits: soon, and then not again for a while.

use sqlx::{AssertSqlSafe, SqliteExecutor};

use super::requests::WAITING;
use crate::store::Store;

/// People who come together make one notice.
const GATHER_MS: i64 = 30 * 1000;
/// The least time between two notices, and what somebody gets who can end the wait themselves.
pub const NOTICE_EVERY_MS: i64 = 10 * 60 * 1000;

/// Up to when everybody who waited has been told of.
const TOLD_UNTIL: &str = "join_notice_until";

/// From when others have to do something about `pending_members p`.
const NEEDED_FROM: &str =
    "(p.since + CASE WHEN p.approval_due OR p.returning_due THEN 0 ELSE ? END)";

/// A time ahead of `now` comes from a clock that was wrong, and would silence every notice.
async fn told_until(db: impl SqliteExecutor<'_>, now: i64) -> anyhow::Result<Option<i64>> {
    let told: Option<i64> =
        sqlx::query_scalar("SELECT CAST(value AS INTEGER) FROM server_meta WHERE key = ?")
            .bind(TOLD_UNTIL)
            .fetch_optional(db)
            .await?;
    Ok(told.filter(|told| *told <= now))
}

async fn first_untold(db: impl SqliteExecutor<'_>, told: i64) -> anyhow::Result<Option<i64>> {
    let sql = format!("SELECT MIN({NEEDED_FROM}) {WAITING} AND {NEEDED_FROM} > ?");
    Ok(sqlx::query_scalar(AssertSqlSafe(sql))
        .bind(NOTICE_EVERY_MS)
        .bind(NOTICE_EVERY_MS)
        .bind(told)
        .fetch_one(db)
        .await?)
}

/// When a notice about somebody who is needed from `first` on may go out.
fn due_at(first: i64, told: Option<i64>) -> i64 {
    let rested = told.map_or(i64::MIN, |told| told + NOTICE_EVERY_MS);
    first.max(rested) + GATHER_MS
}

impl Store {
    /// When the next notice is due, `None` while everybody who waits has been told of.
    pub async fn next_join_notice_at(&self, now: i64) -> anyhow::Result<Option<i64>> {
        let told = told_until(&self.pool, now).await?;
        let first = first_untold(&self.pool, told.unwrap_or(i64::MIN)).await?;
        Ok(first.map(|first| due_at(first, told)))
    }

    /// Takes the notice that is due at `now`, once, and answers how many people wait.
    pub async fn claim_join_notice(&self, now: i64) -> anyhow::Result<Option<i64>> {
        let mut tx = self.begin_write().await?;
        let told = told_until(&mut *tx, now).await?;
        let first = first_untold(&mut *tx, told.unwrap_or(i64::MIN)).await?;
        if first.is_none_or(|first| due_at(first, told) > now) {
            return Ok(None);
        }
        // Not up to now: a registration that began a moment ago may not be stored yet.
        let until = now - GATHER_MS;
        let sql = format!("SELECT COUNT(*) {WAITING} AND {NEEDED_FROM} <= ?");
        let waiting: i64 = sqlx::query_scalar(AssertSqlSafe(sql))
            .bind(NOTICE_EVERY_MS)
            .bind(until)
            .fetch_one(&mut *tx)
            .await?;
        sqlx::query(
            "INSERT INTO server_meta (key, value) VALUES (?, ?)
             ON CONFLICT (key) DO UPDATE SET value = excluded.value",
        )
        .bind(TOLD_UNTIL)
        .bind(until.to_string())
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(Some(waiting))
    }
}
