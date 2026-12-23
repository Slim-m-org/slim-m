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
//! the same reason gets that far, and nobody once the member has signed in again.

use std::collections::HashMap;
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Arc, LazyLock, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use axum::http::StatusCode;
use tokio::sync::{Semaphore, SemaphorePermit};
use uuid::Uuid;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::messages::messages_bulk::{MAX_BULK_DELETE_IDS, delete_and_publish};
use super::require;
use crate::ids::UserId;
use crate::permissions::Permissions;

/// Most messages of one member that go, so that it ends.
const PER_MEMBER: i64 = 10_000;
/// Most that go before the request is answered.
const AT_ONCE: i64 = 1_000;
const PAUSE: Duration = Duration::from_millis(100);
/// Most members whose messages may wait: the largest bulk ban of a Discord library, and some.
const MOST_WAITING: usize = 256;
const COME_BACK_SECONDS: i64 = 30;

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
static PLACES: Semaphore = Semaphore::const_new(MOST_WAITING);
/// Whose messages wait, and how many at most.
static WAITING: LazyLock<Mutex<HashMap<Uuid, (UserId, i64)>>> = LazyLock::new(Mutex::default);

fn waiting() -> MutexGuard<'static, HashMap<Uuid, (UserId, i64)>> {
    WAITING.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Room for the messages of so many members to wait. Asked for before any of them is removed, so
/// that a refusal leaves everything as it was.
pub(super) struct Places(SemaphorePermit<'static>);

impl Places {
    pub(super) fn book(members: usize) -> Result<Self, ApiError> {
        let permit = PLACES.try_acquire_many(members as u32);
        permit.map(Self).map_err(|_| ApiError::Later {
            status: StatusCode::TOO_MANY_REQUESTS,
            message: "messages of many removed members are still being deleted; try again later, or remove them without deleting messages",
            code: "message_deletion_busy",
            retry_after_seconds: COME_BACK_SECONDS,
        })
    }
}

/// Who deletes, and from when to when the messages were written. The end keeps what somebody
/// writes who has come back in the meantime.
type Act = (UserId, (i64, i64));

pub(super) async fn clear(
    state: &AppState,
    act: Act,
    targets: &[UserId],
    (Places(mut places), AtOnce(left)): (Places, AtOnce),
) -> Result<(), ApiError> {
    for target in targets {
        let most = left.load(Ordering::Relaxed);
        let mut gone = 0;
        while gone < most {
            match delete_batch(state, act, *target, most - gone).await? {
                0 => break,
                some => gone += some,
            }
        }
        left.fetch_sub(gone, Ordering::Relaxed);
        if gone == most
            && let Some(place) = places.split(1)
        {
            let later = Later::new(*target, PER_MEMBER - gone);
            tokio::spawn(clear_later(state.clone(), act, later, place));
        }
    }
    Ok(())
}

/// One member whose messages wait, for as long as they do.
struct Later {
    id: Uuid,
    target: UserId,
}

impl Later {
    fn new(target: UserId, left: i64) -> Self {
        let id = Uuid::now_v7();
        waiting().insert(id, (target, left));
        Self { id, target }
    }

    fn has_left(&self, left: i64) {
        waiting().insert(self.id, (self.target, left));
    }
}

impl Drop for Later {
    fn drop(&mut self) {
        waiting().remove(&self.id);
    }
}

/// Says in the log what goes undone when the process ends now.
pub(crate) fn log_what_is_left() {
    let waiting = waiting();
    if waiting.is_empty() {
        return;
    }
    let members: Vec<String> = waiting.values().map(|(who, _)| who.to_string()).collect();
    tracing::warn!(
        messages = waiting.values().map(|(_, left)| left).sum::<i64>(),
        members = members.join(" "),
        "messages of removed members stay, because the server stops"
    );
}

async fn clear_later(state: AppState, act: Act, later: Later, _place: SemaphorePermit<'static>) {
    let target = later.target;
    let ended = match clear_rest(&state, act, &later).await {
        Ok(ended) => ended,
        // What went wrong is in the log already.
        Err(_) => "it failed",
    };
    tracing::info!(member = %target, ended, "deleting messages of a removed member ended");
}

/// Deletes the rest in turns with the others that wait, and says why it ended.
async fn clear_rest(state: &AppState, act: Act, later: &Later) -> Result<&'static str, ApiError> {
    let (moderator, window) = act;
    let target = later.target;
    let known = waiting().get(&later.id).map_or(0, |(_, left)| *left);
    let store = &state.store;
    // One more shows that there is more than goes.
    let count = store.count_written(target, window, known + 1).await?;
    let mut left = count.min(known);
    later.has_left(left);
    tracing::info!(
        member = %target, %moderator, messages = left,
        "deleting the rest of what a removed member wrote"
    );
    while left > 0 {
        let Ok(_turn) = TURN.acquire().await else {
            break;
        };
        if let Some(why) = why_stop(state, act, target).await? {
            return Ok(why);
        }
        match delete_batch(state, act, target, left).await? {
            0 => break,
            gone => left -= gone,
        }
        later.has_left(left);
        tokio::time::sleep(PAUSE).await;
    }
    Ok(match count > known {
        true => "there is more than is deleted with a member",
        false => "all are gone",
    })
}

/// Why nobody wants this any more, or may.
async fn why_stop(
    state: &AppState,
    (moderator, (_, removed_at)): Act,
    target: UserId,
) -> Result<Option<&'static str>, ApiError> {
    if state.store.was_let_back_since(target, removed_at).await? {
        return Ok(Some("a moderator let them back in"));
    }
    if !state.store.is_here(moderator).await? {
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
    (moderator, window): Act,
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn who_finds_no_place_is_told_to_come_back() {
        let some = Places::book(MOST_WAITING - 1).ok().unwrap();
        let refused = Places::book(2).err();
        assert!(matches!(refused, Some(ApiError::Later { .. })));
        assert!(Places::book(1).is_ok());
        drop(some);
        assert!(Places::book(MOST_WAITING).is_ok());
    }
}
