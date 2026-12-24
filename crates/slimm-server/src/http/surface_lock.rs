// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One press at a time per shared surface.
//!
//! A press reads the stored frame, runs the module on it and stores the result.
//! Two presses that overlap would both start from the same frame and the later
//! store would erase the earlier press. Holding this lock across the whole
//! read-run-store makes each press start from the frame the previous one left.
//! The server is a single process, so an in-memory lock is enough.

use std::collections::HashMap;
use std::sync::{Arc, LazyLock, Mutex, PoisonError};
use std::time::Duration;

use tokio::sync::{Mutex as AsyncMutex, OwnedMutexGuard};

use uuid::Uuid;

use super::error::ApiError;
use super::finish_writes::caller_left;
use crate::ids::{CanvasObjectId, MessageId, UserId};

/// How long a press waits for the ones before it.
const LONGEST_WAIT: Duration = Duration::from_secs(5);

/// How many presses of one member may wait, over all surfaces. Quick taps must not get lost, and
/// each holds a place under `MAX_INFLIGHT_REQUESTS`: it takes 1024 / 20, about 50 members
/// pressing at once, to fill those.
const WAITING_PER_MEMBER: usize = 20;

const TOO_BUSY: ApiError = ApiError::RateLimited {
    retry_after_seconds: 2,
};

static LOCKS: LazyLock<Mutex<HashMap<Uuid, Arc<AsyncMutex<()>>>>> = LazyLock::new(Mutex::default);

static WAITING: LazyLock<Mutex<HashMap<UserId, usize>>> = LazyLock::new(Mutex::default);

/// Waits for the surface's turn; the turn ends when the guard is dropped. For the server's own
/// redraw, which nobody can pile up.
pub(super) async fn lock_surface(message: MessageId) -> OwnedMutexGuard<()> {
    lock_of(message.0).lock_owned().await
}

/// [`lock_surface`] for `member`'s press, which does not wait for ever.
pub(super) async fn surface_turn(
    message: MessageId,
    member: UserId,
) -> Result<OwnedMutexGuard<()>, ApiError> {
    turn(message.0, member).await
}

/// [`lock_surface`] for a module tile on a canvas; ids are UUIDv7, so one map holds both.
pub(super) async fn lock_canvas_tile(object: CanvasObjectId) -> OwnedMutexGuard<()> {
    lock_of(object.0).lock_owned().await
}

/// [`surface_turn`] for a module tile.
pub(super) async fn canvas_tile_turn(
    object: CanvasObjectId,
    member: UserId,
) -> Result<OwnedMutexGuard<()>, ApiError> {
    turn(object.0, member).await
}

async fn turn(key: Uuid, member: UserId) -> Result<OwnedMutexGuard<()>, ApiError> {
    let lock = lock_of(key);
    if let Ok(turn) = Arc::clone(&lock).try_lock_owned() {
        return Ok(turn);
    }
    let _waiting = Waiting::start(member).ok_or(TOO_BUSY)?;
    tokio::select! {
        biased;
        // Nothing is written yet, and whoever tries again would have pressed twice.
        () = caller_left() => Err(TOO_BUSY),
        turn = lock.lock_owned() => Ok(turn),
        () = tokio::time::sleep(LONGEST_WAIT) => Err(TOO_BUSY),
    }
}

fn lock_of(key: Uuid) -> Arc<AsyncMutex<()>> {
    let mut locks = LOCKS.lock().unwrap_or_else(PoisonError::into_inner);
    // An idle surface has no waiter holding its lock, so its entry can go.
    locks.retain(|_, lock| Arc::strong_count(lock) > 1);
    Arc::clone(locks.entry(key).or_default())
}

/// One waiting press, counted until dropped.
struct Waiting(UserId);

impl Waiting {
    fn start(member: UserId) -> Option<Self> {
        let mut waiting = WAITING.lock().unwrap_or_else(PoisonError::into_inner);
        let count = waiting.entry(member).or_default();
        if *count >= WAITING_PER_MEMBER {
            return None;
        }
        *count += 1;
        Some(Self(member))
    }
}

impl Drop for Waiting {
    fn drop(&mut self) {
        let mut waiting = WAITING.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(count) = waiting.get_mut(&self.0) {
            *count -= 1;
            if *count == 0 {
                waiting.remove(&self.0);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test(start_paused = true)]
    async fn a_press_gives_up_after_a_while() {
        let (surface, member) = (MessageId::generate(), UserId::generate());
        let first = surface_turn(surface, member).await.ok().unwrap();
        let begun = tokio::time::Instant::now();
        let second = surface_turn(surface, member).await;
        assert!(matches!(second, Err(ApiError::RateLimited { .. })));
        assert_eq!(begun.elapsed(), LONGEST_WAIT);
        drop(first);
        assert!(surface_turn(surface, member).await.is_ok());
    }

    #[tokio::test(start_paused = true)]
    async fn one_member_cannot_queue_without_end_and_leaves_room_for_others() {
        let (surface, member) = (MessageId::generate(), UserId::generate());
        let first = surface_turn(surface, member).await.ok().unwrap();
        let queue = |member, count| -> Vec<_> {
            let press = move || tokio::spawn(async move { surface_turn(surface, member).await });
            (0..count).map(|_| press()).collect()
        };
        let waiting = queue(member, WAITING_PER_MEMBER);
        tokio::task::yield_now().await;
        let begun = tokio::time::Instant::now();
        assert!(surface_turn(surface, member).await.is_err());
        assert_eq!(begun.elapsed(), Duration::ZERO);

        let other = queue(UserId::generate(), 1);
        tokio::task::yield_now().await;
        drop(first);
        for press in waiting.into_iter().chain(other) {
            assert!(press.await.unwrap().is_ok());
        }
        assert!(WAITING.lock().unwrap().is_empty());
    }
}
