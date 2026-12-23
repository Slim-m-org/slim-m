// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Recording how the hook runs of finished messages went, many in one write:
//! each hook's run stats, and the failure streak its outcome counts toward.

use super::super::Store;
use super::module_health::{background_failure_in, background_ok_in};
use super::module_stats::{RunResult, RunTiming, record_run_in};

/// Which failure streak of its module a hook run moves.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HookStreak {
    /// None: the machine, not the module, decided how it ended.
    Neither,
    /// The breaker's, shared with the module's background runs.
    Breaker,
    /// That of the module's fail-closed hooks, which never turns it off.
    KeptOn,
}

/// One hook run as its message saw it end.
#[derive(Debug, Clone)]
pub struct HookRunRecord<'a> {
    pub module_id: &'a str,
    pub stats_key: &'a str,
    pub result: RunResult,
    pub timing: RunTiming,
    pub streak: HookStreak,
}

impl Store {
    /// Records `runs` in order in one transaction and returns the failure streak after each, 0 when
    /// it succeeded or moved none. A run whose module is gone is skipped.
    pub async fn record_hook_runs(&self, runs: &[HookRunRecord<'_>]) -> anyhow::Result<Vec<i64>> {
        let mut tx = self.begin_write().await?;
        let mut streaks = Vec::with_capacity(runs.len());
        for run in runs {
            streaks.push(match record_in(&mut tx, run).await {
                Ok(streak) => streak,
                Err(err) => {
                    tracing::warn!(%err, module = %run.module_id, "could not record a hook run");
                    0
                }
            });
        }
        tx.commit().await?;
        Ok(streaks)
    }
}

async fn record_in(
    conn: &mut sqlx::SqliteConnection,
    run: &HookRunRecord<'_>,
) -> anyhow::Result<i64> {
    let id = run.module_id;
    record_run_in(conn, (id, run.stats_key), &run.result, run.timing).await?;
    let failed = matches!(run.result, RunResult::Failed(_));
    match (run.streak, failed) {
        (HookStreak::Neither, _) => Ok(0),
        (HookStreak::Breaker, true) => background_failure_in(conn, id).await,
        (HookStreak::KeptOn, true) => hook_failure_in(conn, id).await,
        (HookStreak::Breaker, false) => background_ok_in(conn, id).await.map(|()| 0),
        (HookStreak::KeptOn, false) => hook_ok_in(conn, id).await.map(|()| 0),
    }
}

/// A fail-closed hook run succeeded: its own streak ends, the breaker's is untouched.
async fn hook_ok_in(conn: &mut sqlx::SqliteConnection, module_id: &str) -> anyhow::Result<()> {
    sqlx::query!(
        "UPDATE module_health SET hook_failures = 0 WHERE module_id = ? AND hook_failures > 0",
        module_id
    )
    .execute(conn)
    .await?;
    Ok(())
}

/// A fail-closed hook run failed; returns its streak, which never counts toward turning the module off.
async fn hook_failure_in(
    conn: &mut sqlx::SqliteConnection,
    module_id: &str,
) -> anyhow::Result<i64> {
    let streak = sqlx::query_scalar!(
        r#"INSERT INTO module_health (module_id, hook_failures) VALUES (?, 1)
               ON CONFLICT (module_id) DO UPDATE SET hook_failures = hook_failures + 1
               RETURNING hook_failures AS "streak!: i64""#,
        module_id
    )
    .fetch_one(conn)
    .await?;
    Ok(streak)
}
