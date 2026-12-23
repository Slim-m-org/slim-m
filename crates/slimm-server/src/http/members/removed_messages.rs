// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Deleting what removed members wrote.
//!
//! One request deletes a bounded number at once, for everybody it names together. The rest goes
//! on after the answer, for one request at a time and with a pause after every batch, so that it
//! never keeps the one writer of the database to itself. A restart ends it; removing the member
//! once more goes on where it stopped.

use std::sync::Arc;
use std::sync::atomic::{AtomicI64, Ordering};
use std::time::Duration;

use tokio::sync::Semaphore;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::messages::messages_bulk::{MAX_BULK_DELETE_IDS, delete_and_publish};
use crate::ids::UserId;

/// Most messages of one member that go, so that it ends.
const PER_MEMBER: i64 = 10_000;
/// Most that go before the request is answered.
const AT_ONCE: i64 = 1_000;
const PAUSE: Duration = Duration::from_millis(100);

/// What is left of [`AT_ONCE`]. The Discord-compatible API puts it on requests it makes one after
/// the other for a single one of its own.
#[derive(Clone)]
pub(crate) struct AtOnce(Arc<AtomicI64>);

impl Default for AtOnce {
    fn default() -> Self {
        Self(Arc::new(AtomicI64::new(AT_ONCE)))
    }
}

static ONE_AT_A_TIME: Semaphore = Semaphore::const_new(1);

/// Who deletes, and from when to when the messages were written. The end keeps what somebody
/// writes who has come back in the meantime.
type Act = (UserId, (i64, i64));

pub(super) async fn clear(
    state: &AppState,
    act: Act,
    targets: &[UserId],
    AtOnce(left): AtOnce,
) -> Result<(), ApiError> {
    let mut later = Vec::new();
    for target in targets {
        let most = left.load(Ordering::Relaxed);
        let gone = clear_one(state, act, (*target, most), Duration::ZERO).await?;
        left.fetch_sub(gone, Ordering::Relaxed);
        if gone == most {
            later.push((*target, PER_MEMBER - gone));
        }
    }
    if !later.is_empty() {
        tokio::spawn(clear_later(state.clone(), act, later));
    }
    Ok(())
}

async fn clear_later(state: AppState, act: Act, later: Vec<(UserId, i64)>) {
    let Ok(_turn) = ONE_AT_A_TIME.acquire().await else {
        return;
    };
    for (target, most) in later {
        match clear_one(&state, act, (target, most), PAUSE).await {
            Ok(gone) if gone == most => {
                tracing::warn!("a removed member had written more than is deleted with them");
            }
            Ok(_) => {}
            // What went wrong is in the log already.
            Err(_) => tracing::warn!("messages of a removed member stayed"),
        }
    }
}

/// Deletes at most `most` messages of `target` and says how many that were.
async fn clear_one(
    state: &AppState,
    (moderator, window): Act,
    (target, most): (UserId, i64),
    pause: Duration,
) -> Result<i64, ApiError> {
    let batch = MAX_BULK_DELETE_IDS as i64;
    let mut left = most;
    if left == 0 {
        return Ok(0);
    }
    let store = &state.store;
    for channel in store.channels_written_in(target, window.0).await? {
        while left > 0 {
            let ids = store.message_ids_by_author_since(channel, target, window, batch.min(left));
            let ids = ids.await?;
            if ids.is_empty() {
                break;
            }
            left -= ids.len() as i64;
            delete_and_publish(state, channel, &ids, moderator).await?;
            tokio::time::sleep(pause).await;
        }
    }
    Ok(most - left)
}
