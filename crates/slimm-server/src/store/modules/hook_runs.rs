// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Recording how the hook runs of finished messages went, many in one write:
//! each hook's run stats, and the failure streak its outcome counts toward.

use std::collections::BTreeMap;

use super::super::Store;
use super::module_health::{background_failures_in, background_ok_in};
use super::module_stats::{RunResult, RunTally, RunTiming, record_runs_in};

/// Which failure streak of its module a hook run moves.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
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

/// One module's runs of a batch that move the same streak, reduced to what they do to it.
#[derive(Default)]
struct StreakTally {
    /// Failures before the first success, which carry on the streak from before.
    carried: i64,
    succeeded: bool,
    /// Failures since the last success.
    since: i64,
    /// The longest streak that began after a success.
    longest: i64,
}

impl StreakTally {
    fn add(&mut self, failed: bool) {
        match (failed, self.succeeded) {
            (false, _) => (self.succeeded, self.since) = (true, 0),
            (true, false) => self.carried += 1,
            (true, true) => {
                self.since += 1;
                self.longest = self.longest.max(self.since);
            }
        }
    }
}

impl Store {
    /// Records `runs`, in the order they ended, in one transaction and one write for each hook and
    /// each streak, however many runs there are. Returns the longest failure streak each module
    /// reached meanwhile; a streak nobody moved is left out, and so is a module that is gone.
    pub async fn record_hook_runs<'a>(
        &self,
        runs: &[HookRunRecord<'a>],
    ) -> anyhow::Result<Vec<((&'a str, HookStreak), i64)>> {
        let mut stats: BTreeMap<(&str, &str), RunTally> = BTreeMap::new();
        let mut streaks: BTreeMap<(&'a str, HookStreak), StreakTally> = BTreeMap::new();
        for run in runs {
            let hook = stats.entry((run.module_id, run.stats_key)).or_default();
            hook.add(&run.result, run.timing);
            if run.streak != HookStreak::Neither {
                let streak = streaks.entry((run.module_id, run.streak)).or_default();
                streak.add(matches!(run.result, RunResult::Failed(_)));
            }
        }
        let mut tx = self.begin_write().await?;
        for (hook, tally) in &stats {
            if let Err(err) = record_runs_in(&mut tx, *hook, tally).await {
                tracing::warn!(%err, module = %hook.0, "could not record a hook's runs");
            }
        }
        let mut reached = Vec::with_capacity(streaks.len());
        for (whose, tally) in streaks {
            match record_streak_in(&mut tx, whose, &tally).await {
                Ok(longest) => reached.push((whose, longest)),
                Err(err) => {
                    tracing::warn!(%err, module = %whose.0, "could not count a hook's failures");
                }
            }
        }
        tx.commit().await?;
        Ok(reached)
    }
}

async fn record_streak_in(
    conn: &mut sqlx::SqliteConnection,
    (id, kind): (&str, HookStreak),
    tally: &StreakTally,
) -> anyhow::Result<i64> {
    let carried = failures_in(conn, (id, kind), tally.carried).await?;
    if tally.succeeded {
        match kind {
            HookStreak::KeptOn => hook_ok_in(conn, id).await?,
            _ => background_ok_in(conn, id).await?,
        }
        failures_in(conn, (id, kind), tally.since).await?;
    }
    Ok(carried.max(tally.longest))
}

async fn failures_in(
    conn: &mut sqlx::SqliteConnection,
    (id, kind): (&str, HookStreak),
    count: i64,
) -> anyhow::Result<i64> {
    match (count, kind) {
        (0, _) => Ok(0),
        (_, HookStreak::KeptOn) => hook_failures_in(conn, id, count).await,
        _ => background_failures_in(conn, id, count).await,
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

/// `count` runs of fail-closed hooks failed; returns its streak, which never counts toward turning the module off.
async fn hook_failures_in(
    conn: &mut sqlx::SqliteConnection,
    module_id: &str,
    count: i64,
) -> anyhow::Result<i64> {
    let streak = sqlx::query_scalar!(
        r#"INSERT INTO module_health (module_id, hook_failures) VALUES (?, ?)
               ON CONFLICT (module_id) DO UPDATE
                   SET hook_failures = hook_failures + excluded.hook_failures
               RETURNING hook_failures AS "streak!: i64""#,
        module_id,
        count
    )
    .fetch_one(conn)
    .await?;
    Ok(streak)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tally(runs: &str) -> (i64, bool, i64, i64) {
        let mut tally = StreakTally::default();
        runs.chars().for_each(|run| tally.add(run == 'x'));
        let StreakTally {
            carried,
            succeeded,
            since,
            longest,
        } = tally;
        (carried, succeeded, since, longest)
    }

    #[test]
    fn a_batch_of_runs_moves_a_streak_as_one_run_after_another_would() {
        assert_eq!(tally("xxx"), (3, false, 0, 0));
        assert_eq!(tally("..."), (0, true, 0, 0));
        assert_eq!(tally("xx.x"), (2, true, 1, 1));
        assert_eq!(tally("x.xxxxx.xx"), (1, true, 2, 5));
    }
}
