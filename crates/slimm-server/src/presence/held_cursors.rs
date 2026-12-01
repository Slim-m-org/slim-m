// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Canvas cursors held by a REST client until their ttl lapses, for clients with no socket.
//!
//! The server repeats a held position as a socket client would, so a receiver's own staleness timer never hides it.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use crate::ids::{ChannelId, SessionId, UserId};

/// The longest a single put keeps a cursor on the board.
pub const MAX_TTL: Duration = Duration::from_secs(60);
/// What a put that names no `ttl_seconds` holds the cursor for.
pub const DEFAULT_TTL: Duration = Duration::from_secs(15);
/// How often a held position is sent again, well under a receiver's staleness bound.
pub const REPEAT_EVERY: Duration = Duration::from_secs(3);
/// Boards one user may hold a cursor on at once.
pub const MAX_PER_USER: usize = 4;
/// Held cursors one board carries at once.
pub const MAX_PER_CHANNEL: usize = 16;

/// Viewer connection ids of held cursors start here, clear of the socket connection counter.
const VIEWER_ID_BASE: u64 = 1 << 62;

type Key = (UserId, ChannelId);

struct Held {
    x: f64,
    y: f64,
    expires: Instant,
    next_repeat: Instant,
    session: SessionId,
    generation: u64,
    connection: u64,
}

impl Held {
    fn wake(&self) -> Instant {
        self.expires.min(self.next_repeat)
    }
}

/// Why a cursor could not be held.
#[derive(Debug, PartialEq, Eq)]
pub enum HoldRefused {
    /// The user already holds [`MAX_PER_USER`] boards.
    UserFull,
    /// The board already carries [`MAX_PER_CHANNEL`] cursors.
    ChannelFull,
}

/// What holding a cursor did.
pub struct Hold {
    /// Present when a new timer must run: the cursor's generation, viewer connection and first wake.
    pub timer: Option<(u64, u64, Instant)>,
}

/// What a timer woke up to.
pub enum CursorDue {
    /// Sleep until `next`, sending `resend` first when a repeat is due.
    Wait {
        resend: Option<(f64, f64)>,
        next: Instant,
    },
    /// The ttl lapsed; the viewer connection to drop.
    Ended(u64),
    /// The cursor this timer belonged to is already gone or replaced.
    Gone,
}

#[derive(Clone, Default)]
pub struct HeldCursors {
    held: Arc<Mutex<HashMap<Key, Held>>>,
    next_id: Arc<AtomicU64>,
}

impl HeldCursors {
    /// Holds or moves `user_id`'s cursor on `channel_id` for `ttl`, within the caps.
    pub fn hold(
        &self,
        (user_id, channel_id): Key,
        session: SessionId,
        at: (f64, f64),
        ttl: Duration,
        now: Instant,
    ) -> Result<Hold, HoldRefused> {
        let mut held = lock(&self.held);
        let expires = now + ttl.min(MAX_TTL);
        if let Some(cursor) = held.get_mut(&(user_id, channel_id)) {
            (cursor.x, cursor.y) = at;
            cursor.expires = expires;
            cursor.session = session;
            cursor.next_repeat = now + REPEAT_EVERY;
            return Ok(Hold { timer: None });
        }
        if held.keys().filter(|(user, _)| *user == user_id).count() >= MAX_PER_USER {
            return Err(HoldRefused::UserFull);
        }
        if held.keys().filter(|(_, ch)| *ch == channel_id).count() >= MAX_PER_CHANNEL {
            return Err(HoldRefused::ChannelFull);
        }
        let generation = self.next_id.fetch_add(1, Ordering::Relaxed);
        let connection = VIEWER_ID_BASE + generation;
        let cursor = Held {
            x: at.0,
            y: at.1,
            expires,
            next_repeat: now + REPEAT_EVERY,
            session,
            generation,
            connection,
        };
        let first = cursor.wake();
        held.insert((user_id, channel_id), cursor);
        Ok(Hold {
            timer: Some((generation, connection, first)),
        })
    }

    /// Drops a cursor at once, returning its viewer connection.
    pub fn release(&self, key: Key) -> Option<u64> {
        lock(&self.held).remove(&key).map(|c| c.connection)
    }

    /// Drops the cursor a timer named, returning its viewer connection, or `None` once it is gone.
    pub fn release_generation(&self, key: Key, generation: u64) -> Option<u64> {
        let mut held = lock(&self.held);
        if held.get(&key)?.generation != generation {
            return None;
        }
        held.remove(&key).map(|c| c.connection)
    }

    /// The session holding the cursor `generation` named, or `None` once it is gone.
    pub fn session_of(&self, key: Key, generation: u64) -> Option<SessionId> {
        lock(&self.held)
            .get(&key)
            .filter(|c| c.generation == generation)
            .map(|c| c.session)
    }

    /// A timer's check: ends the cursor when due, else repeats it when its time has come.
    pub fn due(&self, key: Key, generation: u64, now: Instant) -> CursorDue {
        let mut held = lock(&self.held);
        let Some(cursor) = held.get_mut(&key).filter(|c| c.generation == generation) else {
            return CursorDue::Gone;
        };
        if cursor.expires <= now {
            let connection = cursor.connection;
            held.remove(&key);
            return CursorDue::Ended(connection);
        }
        if cursor.next_repeat > now {
            return CursorDue::Wait {
                resend: None,
                next: cursor.wake(),
            };
        }
        cursor.next_repeat = now + REPEAT_EVERY;
        CursorDue::Wait {
            resend: Some((cursor.x, cursor.y)),
            next: cursor.wake(),
        }
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_user_holds_at_most_a_few_boards_and_a_board_a_few_cursors() {
        let cursors = HeldCursors::default();
        let (session, now) = (SessionId::generate(), Instant::now());
        let user = UserId::generate();
        for _ in 0..MAX_PER_USER {
            let key = (user, ChannelId::generate());
            assert!(
                cursors
                    .hold(key, session, (0.0, 0.0), DEFAULT_TTL, now)
                    .is_ok()
            );
        }
        let over = (user, ChannelId::generate());
        assert_eq!(
            cursors
                .hold(over, session, (0.0, 0.0), DEFAULT_TTL, now)
                .err(),
            Some(HoldRefused::UserFull)
        );
        let channel = ChannelId::generate();
        for _ in 0..MAX_PER_CHANNEL {
            let key = (UserId::generate(), channel);
            assert!(
                cursors
                    .hold(key, session, (0.0, 0.0), DEFAULT_TTL, now)
                    .is_ok()
            );
        }
        let over = (UserId::generate(), channel);
        assert_eq!(
            cursors
                .hold(over, session, (0.0, 0.0), DEFAULT_TTL, now)
                .err(),
            Some(HoldRefused::ChannelFull)
        );
    }

    #[test]
    fn a_held_position_repeats_until_the_ttl_lapses() {
        let cursors = HeldCursors::default();
        let key = (UserId::generate(), ChannelId::generate());
        let start = Instant::now();
        let hold = cursors
            .hold(
                key,
                SessionId::generate(),
                (5.0, 6.0),
                Duration::from_secs(10),
                start,
            )
            .unwrap();
        let (generation, _, first) = hold.timer.unwrap();
        assert_eq!(first, start + REPEAT_EVERY);

        let CursorDue::Wait { resend, .. } = cursors.due(key, generation, start + REPEAT_EVERY)
        else {
            panic!("expected a repeat");
        };
        assert_eq!(resend, Some((5.0, 6.0)));
        let early = start + REPEAT_EVERY + Duration::from_secs(1);
        let CursorDue::Wait { resend, .. } = cursors.due(key, generation, early) else {
            panic!("expected to wait");
        };
        assert_eq!(resend, None);
        assert!(matches!(
            cursors.due(key, generation, start + Duration::from_secs(10)),
            CursorDue::Ended(_)
        ));
        assert!(matches!(
            cursors.due(key, generation, start + Duration::from_secs(11)),
            CursorDue::Gone
        ));
    }
}
