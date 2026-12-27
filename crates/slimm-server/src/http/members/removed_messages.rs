// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Deleting what removed members wrote.
//!
//! One request deletes a bounded number at once, for everybody it names together. The rest goes
//! on after the answer, one batch at a time for all removals and with a pause after each, so that
//! it never keeps the one writer of the database to itself. Everybody whose messages wait has a
//! turn in the same order, so a large clean-up does not hold up a small one.
//!
//! It ends early when the moderator could not begin it any more, when a moderator lets the member
//! back in, and with the process. Nothing takes it up again by itself. Banning the member once
//! more does, but the time asked for counts from then. After a kick only the same moderator with
//! the same reason gets that far, and nobody once the member has signed in again. Signing in again
//! spares nobody what they wrote before: only a moderator can.

use std::sync::Arc;
use std::sync::atomic::{AtomicI64, Ordering};
use std::time::Duration;

use tokio::sync::Semaphore;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::messages::messages_bulk::{MAX_BULK_DELETE_IDS, delete_and_publish};
use super::require;
use crate::ids::UserId;
use crate::permissions::Permissions;

mod places;

pub(super) use places::Booked;
use places::Job;
pub use places::hold_removal_places;
pub(crate) use places::log_what_is_left;

/// Most messages of one member that go, so that it ends.
const PER_MEMBER: i64 = 10_000;
/// Most that go before the request is answered.
const AT_ONCE: i64 = 1_000;
const PAUSE: Duration = Duration::from_millis(100);
/// How often in a row a batch may fail, and how long the next try waits.
const TRIES: u32 = 3;
const TRY_AGAIN: Duration = Duration::from_secs(1);

/// What is left of [`AT_ONCE`]. The Discord-compatible API puts it on requests it makes one after
/// the other for a single one of its own.
#[derive(Clone)]
pub(crate) struct AtOnce(Arc<AtomicI64>);

impl Default for AtOnce {
    fn default() -> Self {
        Self(Arc::new(AtomicI64::new(AT_ONCE)))
    }
}

/// Hands out turns in the order they were asked for.
static TURN: Semaphore = Semaphore::const_new(1);

/// Deletes what the booked members wrote in `window`.
pub(super) async fn clear(
    state: &AppState,
    (moderator, window): (UserId, (i64, i64)),
    targets: &[UserId],
    (booked, AtOnce(left)): (Booked, AtOnce),
) -> Result<(), ApiError> {
    for target in targets {
        let most = left.load(Ordering::Relaxed);
        let mut gone = 0;
        while gone < most {
            match delete_batch(state, (moderator, window), *target, most - gone).await? {
                0 => break,
                some => gone += some,
            }
        }
        left.fetch_sub(gone, Ordering::Relaxed);
        if gone == most {
            let job = Job::new((moderator, booked.at), window, PER_MEMBER - gone);
            let is_anew = match places::job_of(*target) {
                Some(known) => {
                    let store = &state.store;
                    store.was_let_back_since(*target, known.removed_at).await?
                }
                None => false,
            };
            if places::leave_to_job(*target, job, is_anew) {
                crate::sleep::work::spawn("clean_up", clear_later(state.clone(), *target));
            }
        }
    }
    Ok(())
}

/// Frees the place also when the job fails or panics.
struct Running {
    target: UserId,
    is_over: bool,
}

impl Drop for Running {
    fn drop(&mut self) {
        while !self.is_over
            && let Some(job) = places::job_of(self.target)
        {
            self.is_over = places::end(self.target, job);
        }
    }
}

/// Deletes the rest in turns with the others that wait.
async fn clear_later(state: AppState, target: UserId) {
    let mut running = Running {
        target,
        is_over: false,
    };
    let Some(mut job) = places::job_of(target) else {
        return;
    };
    let store = &state.store;
    if let Ok(count) = store.count_written(target, job.window, job.left).await {
        places::has_left(target, job, count);
        tracing::info!(
            member = %target, moderator = %job.moderator, messages = count,
            "deleting the rest of what a removed member wrote"
        );
    }
    let mut failed = 0;
    let ended = loop {
        let turn = TURN.acquire().await;
        job = places::job_of(target).unwrap_or(job);
        match batch_or_end(&state, target, job).await {
            Ok(Step::Gone(gone)) => {
                failed = 0;
                places::has_left(target, job, job.left - gone);
                // The others wait for it too, which is what keeps the writer free.
                tokio::time::sleep(PAUSE).await;
            }
            Ok(Step::End(why)) if places::end(target, job) => {
                running.is_over = true;
                break why;
            }
            Ok(Step::End(_)) => continue,
            Err(_) if failed + 1 < TRIES => {
                failed += 1;
                drop(turn);
                tokio::time::sleep(TRY_AGAIN).await;
                continue;
            }
            // What went wrong is in the log already.
            Err(_) => break "it failed",
        }
    };
    drop(running);
    tracing::info!(member = %target, ended, "deleting messages of a removed member ended");
}

enum Step {
    Gone(i64),
    End(&'static str),
}

async fn batch_or_end(state: &AppState, target: UserId, job: Job) -> Result<Step, ApiError> {
    if let Some(why) = why_stop(state, target, job).await? {
        return Ok(Step::End(why));
    }
    let is_all = state.store.count_written(target, job.window, 1).await? == 0;
    if is_all || job.left <= 0 {
        return Ok(Step::End(match is_all {
            true => "all are gone",
            false => "there is more than is deleted with a member",
        }));
    }
    let gone = delete_batch(state, (job.moderator, job.window), target, job.left).await?;
    Ok(Step::Gone(gone))
}

/// Why nobody wants this any more, or may.
async fn why_stop(
    state: &AppState,
    target: UserId,
    job: Job,
) -> Result<Option<&'static str>, ApiError> {
    let (store, moderator) = (&state.store, job.moderator);
    if store.was_let_back_since(target, job.removed_at).await? {
        return Ok(Some("a moderator let them back in"));
    }
    if !store.is_here(moderator).await? {
        return Ok(Some("the moderator is not here any more"));
    }
    match require(state, moderator, Permissions::BAN_MEMBERS).await {
        Ok(()) => Ok(None),
        Err(ApiError::Forbidden | ApiError::ForbiddenBecause(_)) => {
            Ok(Some("the moderator may not ban any more"))
        }
        Err(err) => Err(err),
    }
}

/// Deletes at most `most` messages of `target` in one channel, and says how many that were.
async fn delete_batch(
    state: &AppState,
    (moderator, window): (UserId, (i64, i64)),
    target: UserId,
    most: i64,
) -> Result<i64, ApiError> {
    let most = most.min(MAX_BULK_DELETE_IDS as i64);
    let store = &state.store;
    for channel in store.channels_written_in(target, window.0).await? {
        let ids = store.message_ids_by_author_since(channel, target, window, most);
        let ids = ids.await?;
        if !ids.is_empty() {
            delete_and_publish(state, channel, &ids, moderator).await?;
            return Ok(ids.len() as i64);
        }
    }
    Ok(0)
}
