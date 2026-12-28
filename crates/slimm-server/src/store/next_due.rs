// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! When the background sweeps next have something to do, for a server that sleeps in between.
//!
//! Each question here is the matching sweep's own condition, turned from "is it time" into "when".
//! They have to stay the same: a moment named here that its sweep then does not act on keeps
//! the server awake for nothing, and one that is missing leaves work undone until somebody visits.

use anyhow::Context;
use sqlx::AssertSqlSafe;

use super::{
    CALL_HISTORY_RETENTION_DAYS, CANVAS_OPEN_SQL, Store, VOICE_SESSION_RETENTION_DAYS, debug_logs,
    screen_stamps, trial_accounts,
};

const DAY_MS: i64 = 24 * 60 * 60 * 1000;

/// A sweep that keeps a promise about age, and when the first thing it deletes is old enough.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AgeingOut {
    /// The name its runs are recorded under.
    pub sweep: &'static str,
    pub at: i64,
}

impl Store {
    /// When the next finished export runs out, which is swept also while the Space is read only.
    pub async fn next_export_expiry(&self) -> anyhow::Result<Option<i64>> {
        self.first("SELECT MIN(expires_at) FROM data_exports WHERE status = 'ready'")
            .await
    }

    /// The next moment that somebody waits for: a poll that runs out, a module's timer, a scene
    /// that redraws itself, an archive or a copy from Discord that ends.
    pub async fn next_appointment(&self) -> anyhow::Result<Option<i64>> {
        let sql = format!(
            "SELECT MIN(at) FROM (
               SELECT MIN(close_at) AS at FROM polls WHERE end_told = 0 AND close_at IS NOT NULL
               UNION ALL SELECT MIN(run_at) FROM module_timers
               UNION ALL SELECT MIN(due_at) FROM scene_refreshes
               UNION ALL SELECT MIN(s.refresh_due_at) FROM canvas_tile_scenes s
                 JOIN channels c ON c.id = s.channel_id
                 WHERE s.refresh_due_at IS NOT NULL AND c.deleted_at IS NULL AND {CANVAS_OPEN_SQL}
               UNION ALL SELECT MIN(expires_at) FROM data_exports WHERE status = 'ready'
               UNION ALL SELECT MIN(updated_at + CASE origin WHEN 'slack' THEN ?2 ELSE ?1 END) FROM discord_imports
                 WHERE state IN ('waiting', 'ready', 'paused')
                   AND id = (SELECT id FROM discord_imports ORDER BY created_at DESC, id DESC LIMIT 1))"
        );
        sqlx::query_scalar(AssertSqlSafe(sql))
            .bind(crate::discord::import::RESTS_AT_MOST_MS)
            .bind(crate::discord::import::A_FILE_RESTS_MS)
            .fetch_one(&self.pool)
            .await
            .context("read the next appointment")
    }

    /// What the retention sweeps delete next, one entry for each sweep that has anything at all.
    pub async fn ageing_out(&self) -> anyhow::Result<Vec<AgeingOut>> {
        let transcripts = match self.call_transcript_retention_days().await? {
            Some(days) => self
                .first("SELECT MIN(ended_at) FROM call_transcripts WHERE ended_at IS NOT NULL")
                .await?
                .map(|ended| ended + days * DAY_MS),
            None => None,
        };
        let events = self.first("SELECT MIN(at) FROM voice_call_events").await?;
        let sessions = self
            .first("SELECT MIN(left_at) FROM voice_sessions WHERE left_at IS NOT NULL")
            .await?;
        let logs = self.first("SELECT MIN(created_at) FROM debug_logs").await?;
        let purges = self
            .first("SELECT MIN(started_at) FROM account_purges")
            .await?;
        let module_purges = self
            .first("SELECT MIN(started_at) FROM module_data_purges")
            .await?;
        let trials = self
            .first("SELECT MIN(last_seen_at) FROM sweepable_trials")
            .await?;
        let stamps = self
            .first(
                "SELECT MIN(s.created_at) FROM screen_stamps s LEFT JOIN reports r ON r.id = s.report_id
                  WHERE s.report_id IS NULL OR r.id IS NULL OR r.resolved_at IS NOT NULL",
            )
            .await?;
        let (marks, waiting) = self.next_join_expiry().await?;
        let after = |at: Option<i64>, age: i64| at.map(|at| at + age);
        let found = [
            (
                "message_retention",
                self.first_message_past_retention().await?,
            ),
            ("call_transcripts", transcripts),
            (
                "call_history",
                after(events, CALL_HISTORY_RETENTION_DAYS * DAY_MS),
            ),
            (
                "voice_sessions",
                after(sessions, VOICE_SESSION_RETENTION_DAYS * DAY_MS),
            ),
            ("token", after(logs, debug_logs::DEBUG_LOG_RETENTION_MS)),
            (
                "token",
                after(purges, crate::sweeps::INTERRUPTED_PURGE_AFTER_MS),
            ),
            ("token", marks),
            ("trial_accounts", waiting),
            ("module_purges", module_purges),
            (
                "trial_accounts",
                after(trials, trial_accounts::TRIAL_IDLE_MS),
            ),
            (
                "attachments",
                after(stamps, screen_stamps::SCREEN_STAMP_TTL_MS),
            ),
        ];
        let found = found.into_iter();
        Ok(found
            .filter_map(|(sweep, at)| at.map(|at| AgeingOut { sweep, at }))
            .collect())
    }

    async fn first(&self, sql: &'static str) -> anyhow::Result<Option<i64>> {
        sqlx::query_scalar(sql)
            .fetch_one(&self.pool)
            .await
            .context("read what ages out next")
    }

    /// When the first live message passes the window of its channel, its thread's parent or the
    /// Space, as `expired_candidates` counts it; what is left in a deleted channel is past it now.
    async fn first_message_past_retention(&self) -> anyhow::Result<Option<i64>> {
        let space_days = self.message_retention_days().await?;
        sqlx::query_scalar(
            "SELECT MIN(at) FROM (
               SELECT CASE WHEN is_gone THEN created_at ELSE created_at + days * ?2 END AS at FROM (
                 SELECT COALESCE(cr.retention_days, ?1) AS days,
                        (c.deleted_at IS NOT NULL OR p.deleted_at IS NOT NULL)
                          AND NOT (c.parent_message_id IS NULL AND EXISTS (
                            SELECT 1 FROM discord_channels d WHERE d.channel_id = c.id AND d.kind IN (10, 11))) AS is_gone,
                        (SELECT MIN(m.created_at) FROM messages m
                          WHERE m.channel_id = c.id AND m.deleted_at IS NULL) AS created_at
                   FROM channels c
                   LEFT JOIN messages pm ON pm.id = c.parent_message_id
                   LEFT JOIN channels p ON p.id = pm.channel_id
                   LEFT JOIN channel_retention cr ON cr.channel_id = COALESCE(pm.channel_id, c.private_under, c.id))
                WHERE days > 0 OR is_gone)",
        )
        .bind(space_days)
        .bind(DAY_MS)
        .fetch_one(&self.pool)
        .await
        .context("read which message ages out next")
    }
}
