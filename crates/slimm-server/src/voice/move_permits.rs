// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who may be in a call they may not connect to, because a bot moved them there.
//!
//! A permit is one person's, for one channel and one stay: offered by the move, taken up by the
//! first connection, over when that connection is. In memory, so a restart ends all of them.
//! The reasoning is in docs/discord-compat/operations.md, "Moving somebody between calls".

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use crate::ids::{ChannelId, UserId};

/// How long the person's app has to follow the move.
pub const OFFER: Duration = Duration::from_secs(30);

enum State {
    /// Until then the person may ask for a token and connect.
    Offered(Instant),
    /// They are there. The connection's own id, once the media server has named it.
    Inside(Option<String>),
}

/// The one permit each person can have.
#[derive(Clone, Default)]
pub struct MovePermits {
    held: Arc<Mutex<HashMap<UserId, (ChannelId, State)>>>,
}

impl MovePermits {
    /// Lets `user` follow a move into `channel`, in place of any earlier permit.
    pub fn offer(&self, user: UserId, channel: ChannelId) {
        self.offer_at(user, channel, Instant::now());
    }

    pub fn offer_at(&self, user: UserId, channel: ChannelId, now: Instant) {
        let mut held = self.lock();
        held.retain(|_, (_, state)| !matches!(state, State::Offered(until) if *until <= now));
        held.insert(user, (channel, State::Offered(now + OFFER)));
    }

    /// Whether `user` may ask for the token that takes them into `channel`.
    pub fn may_enter(&self, user: UserId, channel: ChannelId) -> bool {
        self.lock().get(&user).is_some_and(|(to, state)| {
            *to == channel && matches!(state, State::Offered(until) if Instant::now() < *until)
        })
    }

    /// Whether `user` may be in `channel` at this moment.
    pub fn may_stay(&self, user: UserId, channel: ChannelId) -> bool {
        self.lock().get(&user).is_some_and(|(to, state)| {
            *to == channel
                && match state {
                    State::Offered(until) => Instant::now() < *until,
                    State::Inside(_) => true,
                }
        })
    }

    /// The person's app says that it is in the call.
    pub fn beat(&self, user: UserId, channel: ChannelId) {
        if let Some((to, state)) = self.lock().get_mut(&user)
            && *to == channel
            && matches!(state, State::Offered(until) if Instant::now() < *until)
        {
            *state = State::Inside(None);
        }
    }

    /// The media server says that the connection `sid` joined. A second connection is a second
    /// entry, which the move did not allow.
    pub fn joined(&self, user: UserId, channel: ChannelId, sid: &str) {
        let mut held = self.lock();
        let Some((to, state)) = held.get_mut(&user) else {
            return;
        };
        if *to != channel {
            return;
        }
        let is_first = match state {
            State::Offered(until) => Instant::now() < *until,
            State::Inside(None) => true,
            State::Inside(Some(known)) => known == sid,
        };
        match is_first {
            true => *state = State::Inside(Some(sid.to_owned())),
            false => drop(held.remove(&user)),
        }
    }

    /// The media server says that the connection `sid` left.
    pub fn left(&self, user: UserId, channel: ChannelId, sid: &str) {
        let mut held = self.lock();
        let is_other = |state: &State| matches!(state, State::Inside(Some(known)) if known != sid);
        if held
            .get(&user)
            .is_some_and(|(to, state)| *to == channel && !is_other(state))
        {
            held.remove(&user);
        }
    }

    /// The person is out of `channel`, by themselves or not.
    pub fn end(&self, user: UserId, channel: ChannelId) {
        let mut held = self.lock();
        if held.get(&user).is_some_and(|(to, _)| *to == channel) {
            held.remove(&user);
        }
    }

    /// Nobody is in `channel` any more. Who is still on the way there keeps their offer.
    pub fn end_room(&self, channel: ChannelId) {
        let is_inside = |state: &State| matches!(state, State::Inside(_));
        self.lock()
            .retain(|_, (to, state)| *to != channel || !is_inside(state));
    }

    fn lock(&self) -> MutexGuard<'_, HashMap<UserId, (ChannelId, State)>> {
        self.held.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn moved() -> (MovePermits, UserId, ChannelId) {
        let (permits, user, channel) = (
            MovePermits::default(),
            UserId::generate(),
            ChannelId::generate(),
        );
        permits.offer(user, channel);
        (permits, user, channel)
    }

    #[test]
    fn an_offer_is_for_one_person_one_channel_and_a_short_time() {
        let (permits, user, channel) = moved();
        assert!(permits.may_enter(user, channel) && permits.may_stay(user, channel));
        assert!(!permits.may_enter(UserId::generate(), channel));
        assert!(!permits.may_enter(user, ChannelId::generate()));
        let long_ago = Instant::now().checked_sub(OFFER).unwrap();
        permits.offer_at(user, channel, long_ago);
        assert!(!permits.may_enter(user, channel) && !permits.may_stay(user, channel));
        permits.joined(user, channel, "PA_late");
        permits.beat(user, channel);
        assert!(!permits.may_stay(user, channel));
    }

    #[test]
    fn it_is_over_with_the_first_connection() {
        let (permits, user, channel) = moved();
        permits.beat(user, channel);
        permits.joined(user, channel, "PA_1");
        assert!(permits.may_stay(user, channel));
        assert!(!permits.may_enter(user, channel), "no second token");
        permits.left(user, channel, "PA_other");
        assert!(permits.may_stay(user, channel));
        permits.left(user, channel, "PA_1");
        assert!(!permits.may_stay(user, channel));
        permits.joined(user, channel, "PA_2");
        assert!(!permits.may_stay(user, channel));
    }

    #[test]
    fn a_second_connection_ends_it_though_nobody_heard_the_first_one_leave() {
        let (permits, user, channel) = moved();
        permits.joined(user, channel, "PA_1");
        permits.joined(user, channel, "PA_2");
        assert!(!permits.may_stay(user, channel));
    }

    #[test]
    fn the_next_move_replaces_it() {
        let (permits, user, channel) = moved();
        permits.offer(user, ChannelId::generate());
        assert!(!permits.may_enter(user, channel));
    }

    #[test]
    fn a_room_that_emptied_ends_it_for_who_was_inside() {
        let (permits, user, channel) = moved();
        permits.end_room(channel);
        assert!(permits.may_enter(user, channel));
        permits.joined(user, channel, "PA_1");
        permits.end_room(channel);
        assert!(!permits.may_stay(user, channel));
    }
}
