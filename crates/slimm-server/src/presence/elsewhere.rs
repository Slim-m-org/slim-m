// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whether a connected person has another Space on their screen, carried on the live presence entry
//! and never stored.
//!
//! A client says only "not on screen here", never which Space is. A socket that says nothing, as
//! every older client's, counts as here, and so does a person with one such socket among many.

use std::collections::HashSet;

use super::{Entry, IDLE_TIMEOUT, PresenceTracker, Status, Visibility, lock};
use crate::ids::UserId;

#[derive(Default)]
pub(super) struct Screens {
    /// The sockets whose client shows another Space.
    off: HashSet<u64>,
    /// What everybody is told: `off` as it was when it last settled.
    told: bool,
}

impl Entry {
    /// Whether no socket of theirs shows this Space.
    fn is_off_screen(&self) -> bool {
        self.screens.off.len() >= self.connections as usize
    }

    /// Makes what others are told what is so now; true when that shows them something else.
    fn settle_screens(&mut self) -> bool {
        let now = self.is_off_screen();
        std::mem::replace(&mut self.screens.told, now) != now && self.is_plainly_online()
    }

    /// A change told about anybody else would show nothing, and only hint at what they do.
    fn is_plainly_online(&self) -> bool {
        self.visibility.unwrap_or_default() == Visibility::Online
            && self.last_active.elapsed() < IDLE_TIMEOUT
    }
}

impl PresenceTracker {
    /// Records what `connection` says about its screen. True when others were told otherwise, so
    /// that [`Self::settle_screens`] is due in a moment.
    pub fn put_on_screen(&self, user_id: UserId, connection: u64, is_elsewhere: bool) -> bool {
        let mut state = lock(&self.state);
        let Some(entry) = state.get_mut(&user_id) else {
            return false;
        };
        if is_elsewhere {
            entry.screens.off.insert(connection);
        } else {
            entry.screens.off.remove(&connection);
        }
        entry.is_off_screen() != entry.screens.told
    }

    /// Takes over what the person's sockets say by now. True when others have to be told.
    pub fn settle_screens(&self, user_id: UserId) -> bool {
        let mut state = lock(&self.state);
        state.get_mut(&user_id).is_some_and(Entry::settle_screens)
    }

    /// Takes over what others were `told` by an earlier server. True when it is no longer so.
    pub(crate) fn was_told_elsewhere(&self, user_id: UserId, told: bool) -> bool {
        let mut state = lock(&self.state);
        state.get_mut(&user_id).is_some_and(|entry| {
            entry.screens.told = told;
            entry.is_off_screen() != told
        })
    }

    /// What others are told of them, were they plainly online.
    pub(crate) fn is_told_elsewhere(&self, user_id: UserId) -> bool {
        let state = lock(&self.state);
        state.get(&user_id).is_some_and(|entry| entry.screens.told)
    }

    /// Whether `target` is told as looking at another Space: only ever beside a plain
    /// [`Status::Online`], so nobody who is away, busy or appears offline gives it away.
    pub fn is_elsewhere_at(&self, target: UserId, status: Status) -> bool {
        let is_told = |entry: &Entry| entry.screens.told;
        status == Status::Online && lock(&self.state).get(&target).is_some_and(is_told)
    }

    /// What `connection` itself last said, for the server that takes the socket up after a sleep.
    pub(crate) fn is_off_screen(&self, user_id: UserId, connection: u64) -> bool {
        let state = lock(&self.state);
        state
            .get(&user_id)
            .is_some_and(|entry| entry.screens.off.contains(&connection))
    }

    /// Forgets a socket that closed; what the ones that are left show is still to be settled.
    pub(crate) fn forget_screen(&self, user_id: UserId, connection: u64) {
        if let Some(entry) = lock(&self.state).get_mut(&user_id) {
            entry.screens.off.remove(&connection);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn online() -> (PresenceTracker, UserId) {
        let (tracker, user) = (PresenceTracker::new(), UserId::generate());
        tracker.connect(user);
        (tracker, user)
    }

    #[test]
    fn others_are_told_only_what_has_settled() {
        let (tracker, user) = online();
        assert!(tracker.put_on_screen(user, 1, true));
        assert!(!tracker.is_elsewhere_at(user, Status::Online));
        assert!(tracker.settle_screens(user));
        assert!(tracker.is_elsewhere_at(user, Status::Online));
        assert!(!tracker.settle_screens(user), "nothing new");

        assert!(tracker.put_on_screen(user, 1, false));
        assert!(!tracker.put_on_screen(user, 1, true), "back as it was");
        assert!(!tracker.settle_screens(user));
    }

    #[test]
    fn every_socket_must_show_another_space() {
        let (tracker, user) = online();
        tracker.connect(user);
        assert!(!tracker.put_on_screen(user, 1, true), "the other is here");
        assert!(tracker.put_on_screen(user, 2, true));
        assert!(tracker.settle_screens(user));
        tracker.disconnect(user);
        tracker.forget_screen(user, 2);
        assert!(!tracker.settle_screens(user), "the first is elsewhere");
    }

    #[test]
    fn a_socket_that_closes_leaves_what_the_others_show() {
        let (tracker, user) = online();
        tracker.connect(user);
        tracker.put_on_screen(user, 1, true);
        tracker.disconnect(user);
        tracker.forget_screen(user, 2);
        assert!(tracker.settle_screens(user));
        assert!(tracker.is_elsewhere_at(user, Status::Online));
    }

    #[test]
    fn a_switch_is_news_only_about_the_plainly_online() {
        for (visibility, active, is_news) in [
            (Visibility::Online, true, true),
            (Visibility::Online, false, false),
            (Visibility::Away, true, false),
            (Visibility::Dnd, true, false),
            (Visibility::Hidden, true, false),
        ] {
            let (tracker, user) = (PresenceTracker::new(), UserId::generate());
            tracker.connect_as(user, crate::presence::DeviceKind::Unknown, active);
            tracker.load_visibility(user, visibility);
            tracker.put_on_screen(user, 1, true);
            assert_eq!(tracker.settle_screens(user), is_news, "{visibility:?}");
            assert!(tracker.is_told_elsewhere(user), "kept for when it shows");
        }
    }

    #[test]
    fn nobody_but_the_plainly_online_is_elsewhere() {
        let (tracker, user) = online();
        tracker.put_on_screen(user, 1, true);
        tracker.settle_screens(user);
        for status in [Status::Away, Status::Dnd, Status::Offline] {
            assert!(!tracker.is_elsewhere_at(user, status), "{status:?}");
        }
        assert!(!tracker.is_elsewhere_at(UserId::generate(), Status::Online));
    }
}
