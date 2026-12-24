// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How finished hook runs went, written down after the fact: the run stats, the
//! circuit breaker, and a notice when a module's checks keep being stopped by
//! the clock. A verdict never waits for any of it.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, PoisonError};

use crate::admin_alerts::{AlertKind, Notifier};
use crate::http::module_breaker::{keep_on, trip};
use crate::http::{AppState, FAILURE_LIMIT};
use crate::ids::UserId;
use crate::store::{HookRunRecord, HookStreak, InstalledModule, RunResult, RunTiming};

/// Wall clock stops in a row, across messages, that are worth telling an admin about.
pub(super) const STALL_LIMIT: u32 = 5;

/// How a hook run ended, as far as its module's record is concerned.
#[derive(Clone, Copy)]
pub(super) enum Ended {
    Ok,
    /// The module's own fault.
    Failed(&'static str),
    /// Stopped by a wall clock limit, waiting for a slot or running: the machine was too busy.
    Stalled(&'static str),
    /// Never asked, because a limit of its message was used up.
    Skipped(&'static str),
}

/// One hook run waiting to be written down.
pub(super) struct Report {
    pub(super) module: Arc<InstalledModule>,
    pub(super) stats_key: String,
    pub(super) fail_closed: bool,
    /// Whose action the hook was asked about.
    pub(super) sender: UserId,
    /// Set when this sender's failures no longer add to the module's streak.
    pub(super) over_share: bool,
    pub(super) ended: Ended,
    pub(super) timing: RunTiming,
}

impl Report {
    fn streak(&self) -> HookStreak {
        match (self.ended, self.fail_closed) {
            (Ended::Stalled(_) | Ended::Skipped(_), _) => HookStreak::Neither,
            (_, true) => HookStreak::KeptOn,
            (_, false) if self.over_share => HookStreak::Neither,
            (_, false) => HookStreak::Breaker,
        }
    }

    fn counts_toward(&self, module: &str, streak: HookStreak) -> bool {
        self.module.id == module && self.streak() == streak
    }

    fn record(&self) -> HookRunRecord<'_> {
        let result = match self.ended {
            Ended::Ok => RunResult::Ok,
            Ended::Failed(why) | Ended::Stalled(why) | Ended::Skipped(why) => {
                RunResult::Failed(why.to_owned())
            }
        };
        HookRunRecord {
            module_id: &self.module.id,
            stats_key: &self.stats_key,
            result,
            timing: self.timing,
            streak: self.streak(),
        }
    }
}

#[derive(Default)]
pub(super) struct Ledger {
    pending: Mutex<Vec<Report>>,
    /// Held while a batch is written, so batches land in order and pile up into one while they wait.
    writing: tokio::sync::Mutex<()>,
    /// Wall clock stops in a row per module; a run that finishes ends its count.
    stalls: Mutex<HashMap<String, u32>>,
}

impl Ledger {
    pub(super) fn add(&self, reports: Vec<Report>) {
        self.pending
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .extend(reports);
    }

    pub(super) fn stalls(&self, module_id: &str) -> u32 {
        let stalls = self.stalls.lock().unwrap_or_else(PoisonError::into_inner);
        stalls.get(module_id).copied().unwrap_or(0)
    }

    /// The module is gone, so its stops in a row go with it.
    pub(super) fn forget_stalls(&self, module_id: &str) {
        let mut stalls = self.stalls.lock().unwrap_or_else(PoisonError::into_inner);
        stalls.remove(module_id);
    }

    /// Writes down every report so far, those of other messages included, in one go.
    pub(super) async fn settle(&self, state: &AppState) {
        let _turn = self.writing.lock().await;
        let mut batch =
            std::mem::take(&mut *self.pending.lock().unwrap_or_else(PoisonError::into_inner));
        if batch.is_empty() {
            return;
        }
        for module in batch.iter().filter_map(|report| self.count_stall(report)) {
            raise_stalled(state, module).await;
        }
        for report in batch.iter_mut().filter(|report| !report.fail_closed) {
            if count_sender(state, report).await {
                raise_failing(state, &report.module).await;
            }
        }
        let records: Vec<_> = batch.iter().map(Report::record).collect();
        let streaks = match state.store.record_hook_runs(&records).await {
            Ok(streaks) => streaks,
            Err(err) => {
                give_back(state, &batch, &[]);
                tracing::warn!(%err, runs = batch.len(), "could not record hook runs");
                return;
            }
        };
        give_back(state, &batch, &streaks);
        for ((module, kind), streak) in streaks {
            let last = batch.iter().rev().find_map(|report| match report.ended {
                Ended::Failed(why) if report.counts_toward(module, kind) => Some((report, why)),
                _ => None,
            });
            let Some((report, why)) = last else {
                continue;
            };
            if report.fail_closed {
                keep_on(state, &report.module, streak).await;
            } else if state.store.hook_senders().several(module)
                && let Err(err) = trip(state, &report.module, streak, why).await
            {
                tracing::warn!(%err, module, "could not turn a failing module off");
            }
        }
    }

    /// Counts `report` toward its module's stops in a row; the module each time another
    /// [`STALL_LIMIT`] are full, so a notice that could not be written is tried again.
    fn count_stall<'r>(&self, report: &'r Report) -> Option<&'r InstalledModule> {
        let mut stalls = self.stalls.lock().unwrap_or_else(PoisonError::into_inner);
        match report.ended {
            Ended::Skipped(_) => None,
            Ended::Ok | Ended::Failed(_) => {
                stalls.remove(&report.module.id);
                None
            }
            Ended::Stalled(_) => {
                let count = stalls.entry(report.module.id.clone()).or_default();
                *count = count.saturating_add(1);
                count.is_multiple_of(STALL_LIMIT).then_some(&*report.module)
            }
        }
    }
}

/// Notes `report` against its sender; whether an admin should now hear about them.
async fn count_sender(state: &AppState, report: &mut Report) -> bool {
    let senders = state.store.hook_senders();
    let module = report.module.id.as_str();
    let failed = match report.ended {
        Ended::Failed(_) => true,
        // Only a module with something remembered needs to hear of a success.
        Ended::Ok if senders.tracks(module) => false,
        Ended::Ok | Ended::Stalled(_) | Ended::Skipped(_) => return false,
    };
    match state.store.hook_sender_for(report.sender).await {
        Ok(sender) => report.sender = sender,
        Err(err) => tracing::warn!(%err, "could not read whose webhook a hook run was for"),
    }
    if !failed {
        senders.succeeded(module, report.sender);
        return false;
    }
    let outcome = senders.failed(module, report.sender);
    report.over_share = !outcome.counts;
    outcome.alert
}

/// Frees the shares used by failures whose module is not among `stored`.
fn give_back(state: &AppState, batch: &[Report], stored: &[((&str, HookStreak), i64)]) {
    for report in batch {
        let counted =
            report.streak() == HookStreak::Breaker && matches!(report.ended, Ended::Failed(_));
        if counted
            && !stored
                .iter()
                .any(|(whose, _)| report.counts_toward(whose.0, whose.1))
        {
            let senders = state.store.hook_senders();
            senders.not_counted(&report.module.id, report.sender);
        }
    }
}

async fn raise_stalled(state: &AppState, module: &InstalledModule) {
    let detail = format!(
        "This server was too busy to run {}'s checks in time, {STALL_LIMIT} or more times in a row, so some messages went unchecked or were refused. The module stays on.",
        module.name
    );
    tracing::warn!(module = %module.id, "a module's hooks keep being stopped by the clock");
    Notifier::from_state(state)
        .raise(AlertKind::ModuleStalled, &module.id, &detail)
        .await;
}

async fn raise_failing(state: &AppState, module: &InstalledModule) {
    let detail = format!(
        "{}'s check failed {FAILURE_LIMIT} times in a row on one member's actions. The module stays on: it is turned off only when it fails for several members.",
        module.name
    );
    Notifier::from_state(state)
        .raise(AlertKind::ModuleFailing, &module.id, &detail)
        .await;
}
