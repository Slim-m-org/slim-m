// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A module's one-shot timers: a command the host runs once at a time the
//! module chose. One row per (module, command, key), so asking again replaces
//! the pending one instead of stacking.

use super::super::Store;
use crate::ids::{ChannelId, UserId};

/// A timer waiting for its time.
#[derive(Debug, Clone)]
pub struct DueTimer {
    pub module_id: String,
    pub command: String,
    pub key: String,
    pub input: String,
    pub channel_id: Option<ChannelId>,
    pub run_at: i64,
    /// Whose action it goes back to; `None` when the module set it on its own.
    pub armed_by: Option<UserId>,
}

/// What a module asked for, already validated.
pub struct TimerSpec<'a> {
    pub command: &'a str,
    pub key: &'a str,
    pub input: &'a str,
    pub channel_id: Option<ChannelId>,
    pub run_at: i64,
    pub armed_by: Option<UserId>,
}

impl Store {
    /// Sets the timer, or `Ok(false)` when it would be a new one past `max_pending`. A member
    /// whose account went while the run was under way is not kept with it.
    pub async fn set_module_timer(
        &self,
        module_id: &str,
        timer: &TimerSpec<'_>,
        max_pending: i64,
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let replaces = sqlx::query_scalar::<_, i64>(
            "SELECT COUNT(*) FROM module_timers WHERE module_id = ? AND command = ? AND key = ?",
        )
        .bind(module_id)
        .bind(timer.command)
        .bind(timer.key)
        .fetch_one(&mut *tx)
        .await?;
        let pending =
            sqlx::query_scalar::<_, i64>("SELECT COUNT(*) FROM module_timers WHERE module_id = ?")
                .bind(module_id)
                .fetch_one(&mut *tx)
                .await?;
        if replaces == 0 && pending >= max_pending {
            return Ok(false);
        }
        sqlx::query(
            "INSERT INTO module_timers (module_id, command, key, input, channel_id, run_at, armed_by) \
             VALUES (?, ?, ?, ?, ?, ?, (SELECT id FROM users WHERE id = ? AND deleted_at IS NULL)) \
             ON CONFLICT (module_id, command, key) DO UPDATE SET \
                 input = excluded.input, channel_id = excluded.channel_id, run_at = excluded.run_at, \
                 armed_by = excluded.armed_by",
        )
        .bind(module_id)
        .bind(timer.command)
        .bind(timer.key)
        .bind(timer.input)
        .bind(timer.channel_id)
        .bind(timer.run_at)
        .bind(timer.armed_by)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        self.alarms.module_timer.ring();
        Ok(true)
    }

    /// Cancels a pending timer; `Ok(false)` when there was none.
    pub async fn cancel_module_timer(
        &self,
        module_id: &str,
        command: &str,
        key: &str,
    ) -> anyhow::Result<bool> {
        let affected = sqlx::query(
            "DELETE FROM module_timers WHERE module_id = ? AND command = ? AND key = ?",
        )
        .bind(module_id)
        .bind(command)
        .bind(key)
        .execute(&self.writer)
        .await?
        .rows_affected();
        Ok(affected > 0)
    }

    /// When the earliest pending timer is due, in ms.
    pub(crate) async fn next_module_timer_at(&self) -> anyhow::Result<Option<i64>> {
        Ok(sqlx::query_scalar("SELECT MIN(run_at) FROM module_timers")
            .fetch_one(&self.pool)
            .await?)
    }

    /// The timers due at `now`, oldest first, at most `limit`; they stay stored until claimed.
    pub async fn due_module_timers(&self, now: i64, limit: i64) -> anyhow::Result<Vec<DueTimer>> {
        use sqlx::Row;
        let rows = sqlx::query(
            "SELECT module_id, command, key, input, channel_id, run_at, armed_by FROM module_timers \
             WHERE run_at <= ? ORDER BY run_at LIMIT ?",
        )
        .bind(now)
        .bind(limit)
        .fetch_all(&self.pool)
        .await?;
        rows.iter()
            .map(|row| {
                Ok(DueTimer {
                    module_id: row.try_get("module_id")?,
                    command: row.try_get("command")?,
                    key: row.try_get("key")?,
                    input: row.try_get("input")?,
                    channel_id: row.try_get("channel_id")?,
                    run_at: row.try_get("run_at")?,
                    armed_by: row.try_get("armed_by")?,
                })
            })
            .collect()
    }

    /// Takes one due timer to run, as the module has it now; `None` when the module cancelled it
    /// or set it again for later since it was listed. A claimed timer runs at most once: it is not
    /// stored again if the run fails or the process stops first.
    pub async fn claim_module_timer(
        &self,
        timer: &DueTimer,
        now: i64,
    ) -> anyhow::Result<Option<DueTimer>> {
        use sqlx::Row;
        let row = sqlx::query(
            "DELETE FROM module_timers WHERE module_id = ? AND command = ? AND key = ? \
             AND run_at <= ? RETURNING input, channel_id, run_at, armed_by",
        )
        .bind(&timer.module_id)
        .bind(&timer.command)
        .bind(&timer.key)
        .bind(now)
        .fetch_optional(&self.writer)
        .await?;
        row.map(|row| {
            Ok(DueTimer {
                input: row.try_get("input")?,
                channel_id: row.try_get("channel_id")?,
                run_at: row.try_get("run_at")?,
                armed_by: row.try_get("armed_by")?,
                ..timer.clone()
            })
        })
        .transpose()
    }

    /// Puts a claimed timer back that never got to run, unless the module has set the same one again.
    pub async fn release_module_timer(&self, timer: &DueTimer) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO module_timers (module_id, command, key, input, channel_id, run_at, armed_by) \
             VALUES (?, ?, ?, ?, ?, ?, (SELECT id FROM users WHERE id = ? AND deleted_at IS NULL)) \
             ON CONFLICT (module_id, command, key) DO NOTHING",
        )
        .bind(&timer.module_id)
        .bind(&timer.command)
        .bind(&timer.key)
        .bind(&timer.input)
        .bind(timer.channel_id)
        .bind(timer.run_at)
        .bind(timer.armed_by)
        .execute(&self.writer)
        .await?;
        self.alarms.module_timer.ring();
        Ok(())
    }

    /// How many timers the module has waiting.
    pub async fn pending_module_timers(&self, module_id: &str) -> anyhow::Result<i64> {
        Ok(
            sqlx::query_scalar("SELECT COUNT(*) FROM module_timers WHERE module_id = ?")
                .bind(module_id)
                .fetch_one(&self.pool)
                .await?,
        )
    }
}
