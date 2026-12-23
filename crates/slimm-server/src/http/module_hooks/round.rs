// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! All hook runs for one action: they share a budget and an outer time limit,
//! and how they went is written down after the member has their answer. Each is
//! an ordinary module run on the hook lane with no host calls, so a module can
//! only compute an answer from what it was sent.

use std::collections::HashSet;
use std::time::{Duration, Instant};

use super::budget::{Budget, OUT_OF_WALL};
use super::ledger::{Ended, Report};
use super::registry::Entry;
use super::{failure_category, stats_key};
use crate::http::AppState;
use crate::http::module_breaker::{was_out_of_time, was_turned_away};
use crate::http::module_run::{NOT_STARTED, run_hook};
use crate::ids::UserId;
use crate::store::{RunTiming, now_ms};

/// How one hook run ended.
pub(super) enum Verdict {
    /// The module answered; this is its reply text.
    Reply(String),
    /// The module trapped, ran out of budget, answered `ok:false` or answered nonsense.
    Failed(&'static str),
    /// The run could not start or finish through no fault of the module; the limit that was hit.
    Unavailable(&'static str),
}

pub(super) struct Round<'a> {
    pub(super) state: &'a AppState,
    member: UserId,
    budget: Budget,
    reports: Vec<Report>,
    /// The hooks the round's own limits already cut short, each reported once.
    limited: HashSet<(String, String)>,
    ran: bool,
}

impl<'a> Round<'a> {
    /// A round for `member`'s action; `runs` is each hook's module and how often it may run.
    pub(super) fn open<'m>(
        state: &'a AppState,
        member: UserId,
        runs: impl IntoIterator<Item = (&'m str, usize)>,
    ) -> Self {
        Self {
            state,
            member,
            budget: Budget::for_runs(runs),
            reports: Vec::new(),
            limited: HashSet::new(),
            ran: false,
        }
    }

    /// Whether any hook ran, so whoever is asking may have waited for seconds.
    pub(super) fn ran(&self) -> bool {
        self.ran
    }

    /// Runs `entry` once and returns its answer as soon as there is one.
    pub(super) async fn run(&mut self, entry: &Entry, (command, input): (&str, &str)) -> Verdict {
        let module = entry.module.id.as_str();
        let key = stats_key(command, &entry.decl);
        let left = match self.budget.left(module) {
            Ok(left) => left,
            Err(limit) => {
                self.cut_short(entry, key, Ended::Skipped(limit), Duration::ZERO);
                return Verdict::Unavailable(limit);
            }
        };
        self.ran = true;
        let started = Instant::now();
        let run = run_hook(self.state, &entry.module, (self.member, command, input));
        let Ok((ran, fuel)) = tokio::time::timeout(left, run).await else {
            self.cut_short(entry, key, Ended::Stalled(OUT_OF_WALL), started.elapsed());
            return Verdict::Unavailable(OUT_OF_WALL);
        };
        self.budget.charge(module, fuel.unwrap_or(0));
        let (ended, verdict) = match ran {
            Ok(outcome) if outcome.ok => (Ended::Ok, Verdict::Reply(outcome.payload)),
            Ok(outcome) => {
                let why = failure_category(&outcome);
                if was_turned_away(&outcome) || was_out_of_time(&outcome) {
                    (Ended::Stalled(why), Verdict::Unavailable(why))
                } else {
                    (Ended::Failed(why), Verdict::Failed(why))
                }
            }
            Err(_) => (Ended::Failed(NOT_STARTED), Verdict::Failed(NOT_STARTED)),
        };
        self.report(entry, key, ended, (started.elapsed(), fuel));
        verdict
    }

    /// Reports a hook this round's limits kept from an answer, once however many texts that was.
    fn cut_short(&mut self, entry: &Entry, key: String, ended: Ended, took: Duration) {
        if self.limited.insert((entry.module.id.clone(), key.clone())) {
            self.report(entry, key, ended, (took, None));
        }
    }

    fn report(
        &mut self,
        entry: &Entry,
        stats_key: String,
        ended: Ended,
        (took, fuel): (Duration, Option<u64>),
    ) {
        self.reports.push(Report {
            module: entry.module.clone(),
            stats_key,
            fail_closed: entry.fail_closed,
            ended,
            timing: RunTiming {
                at: now_ms(),
                duration_ms: i64::try_from(took.as_millis()).unwrap_or(i64::MAX),
                fuel_used: fuel.and_then(|fuel| i64::try_from(fuel).ok()),
            },
        });
    }
}

/// On drop, so runs that finished are recorded also when the member hung up halfway.
impl Drop for Round<'_> {
    fn drop(&mut self) {
        let reports = std::mem::take(&mut self.reports);
        if reports.is_empty() {
            return;
        }
        self.state.dock.hooks().ledger.add(reports);
        if let Ok(runtime) = tokio::runtime::Handle::try_current() {
            let state = self.state.clone();
            runtime.spawn(async move { state.dock.hooks().settle(&state).await });
        }
    }
}
