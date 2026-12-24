// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! All hook runs for one action: they share a budget and an outer time limit,
//! and how they went is written down after the member has their answer. Each is
//! an ordinary module run on the hook lane with no host calls, so a module can
//! only compute an answer from what it was sent.

use std::collections::HashSet;
use std::time::{Duration, Instant};

use tokio::sync::OwnedSemaphorePermit;

use super::budget::{Budget, OUT_OF_WALL};
use super::ledger::{Ended, Report};
use super::registry::Entry;
use super::{failure_category, stats_key};
use crate::http::AppState;
use crate::http::error::ApiError;
use crate::http::module_breaker::{was_out_of_time, was_turned_away};
use crate::http::module_run::{NOT_STARTED, run_hook};
use crate::ids::UserId;
use crate::module_runtime::{HOOK_QUEUE_WAIT, hook_share};
use crate::store::{RunTiming, now_ms};

const TOO_LONG: &str = "the message holds more text than the hook could check";

/// The refusal of a message that is itself why its hooks could not read all of it.
pub(super) fn too_long() -> ApiError {
    ApiError::BadRequest("this message has too much text to check; send it in smaller parts")
}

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
    /// Whether the machine already kept a run from finishing, so a limit reached later is its doing.
    stalled: bool,
    /// The member's own share of the hook lane, `None` when no hook applies.
    share: Option<OwnedSemaphorePermit>,
}

impl<'a> Round<'a> {
    /// A round for `member`'s action; `runs` is each hook's module and how often it may run.
    ///
    /// Refused as a rate limit when the member's own earlier actions keep it waiting for all of
    /// `wait`: that is no fault of the hooks, so they are not passed over for it.
    pub(super) async fn open<'m>(
        state: &'a AppState,
        (member, wait): (UserId, Duration),
        runs: impl IntoIterator<Item = (&'m str, usize)>,
    ) -> Result<Self, ApiError> {
        let runs: Vec<_> = runs.into_iter().filter(|(_, times)| *times > 0).collect();
        let share = match runs.is_empty() {
            true => None,
            false => Some(
                hook_share(member, wait)
                    .await
                    .ok_or(ApiError::RateLimited {
                        retry_after_seconds: HOOK_QUEUE_WAIT.as_secs(),
                    })?,
            ),
        };
        Ok(Self {
            state,
            member,
            budget: Budget::for_runs(runs),
            reports: Vec::new(),
            limited: HashSet::new(),
            stalled: false,
            share,
        })
    }

    /// Whether any hook applies, so whoever is asking may have waited for seconds.
    pub(super) fn hooked(&self) -> bool {
        self.share.is_some()
    }

    /// Whether `module` has to look at all remaining texts at once now, so that it still can.
    pub(super) fn nearly_spent(&self, module: &str, runs: usize) -> bool {
        self.budget.nearly_spent(module, runs)
    }

    /// Runs `entry` once and returns its answer as soon as there is one; an error when the message
    /// is too long to check.
    pub(super) async fn run(
        &mut self,
        entry: &Entry,
        call: (&str, &str),
    ) -> Result<Verdict, ApiError> {
        self.ask(entry, call, false).await
    }

    /// [`Round::run`] on all the texts that are left. A module that cannot answer about so many at
    /// once has not failed: the message is too long.
    pub(super) async fn run_on_the_rest(
        &mut self,
        entry: &Entry,
        call: (&str, &str),
    ) -> Result<Verdict, ApiError> {
        self.ask(entry, call, true).await
    }

    async fn ask(
        &mut self,
        entry: &Entry,
        (command, input): (&str, &str),
        rest: bool,
    ) -> Result<Verdict, ApiError> {
        let module = entry.module.id.as_str();
        let key = stats_key(command, &entry.decl);
        let left = match self.budget.left(module) {
            Ok(left) => left,
            Err(limit) => {
                self.cut_short(entry, key, Ended::Skipped(limit), Duration::ZERO);
                return self.over(limit);
            }
        };
        let started = Instant::now();
        let run = run_hook(self.state, &entry.module, (self.member, command, input));
        let Ok((ran, fuel)) = tokio::time::timeout(left, run).await else {
            let verdict = self.over(OUT_OF_WALL);
            let ended = match verdict {
                Ok(_) => Ended::Stalled(OUT_OF_WALL),
                Err(_) => Ended::Skipped(OUT_OF_WALL),
            };
            self.cut_short(entry, key, ended, started.elapsed());
            return verdict;
        };
        self.budget.charge(module, fuel.unwrap_or(0));
        let (ended, verdict) = match ran {
            Ok(outcome) if outcome.ok => (Ended::Ok, Verdict::Reply(outcome.payload)),
            Ok(outcome) => {
                let why = failure_category(&outcome);
                if was_turned_away(&outcome) || was_out_of_time(&outcome) {
                    self.stalled = true;
                    (Ended::Stalled(why), Verdict::Unavailable(why))
                } else if rest {
                    self.report(
                        entry,
                        key,
                        Ended::Skipped(TOO_LONG),
                        (started.elapsed(), fuel),
                    );
                    return Err(too_long());
                } else {
                    (Ended::Failed(why), Verdict::Failed(why))
                }
            }
            Err(_) => (Ended::Failed(NOT_STARTED), Verdict::Failed(NOT_STARTED)),
        };
        self.report(entry, key, ended, (started.elapsed(), fuel));
        Ok(verdict)
    }

    /// What a run that `limit` prevented means: a refusal when the message itself used it up.
    fn over(&self, limit: &'static str) -> Result<Verdict, ApiError> {
        if self.budget.is_the_messages_doing(limit) && !self.stalled {
            Err(too_long())
        } else {
            Ok(Verdict::Unavailable(limit))
        }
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
            sender: self.member,
            over_share: false,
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
        if tokio::runtime::Handle::try_current().is_ok() {
            let state = self.state.clone();
            crate::sleep::work::spawn("modules", async move {
                state.dock.hooks().settle(&state).await;
            });
        }
    }
}
