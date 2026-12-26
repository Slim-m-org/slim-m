// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Working a voice channel's calls out of its recorded events (decision
//! 0066): a call starts when the room goes from nobody to somebody and ends
//! when it is empty again.

use std::collections::{HashMap, HashSet};

use crate::ids::UserId;
use crate::store::{VoiceEvent, VoiceEventKind};

#[derive(Debug, Clone, PartialEq)]
pub struct Call {
    pub started_at: i64,
    /// None while someone LiveKit still reports is in it.
    pub ended_at: Option<i64>,
    /// Only the events that changed something, oldest first.
    pub events: Vec<VoiceEvent>,
}

/// A finished call shorter than this was someone dropping into an empty
/// channel and back out, which reads as a list of "0m" calls, not history.
pub const MIN_LISTED_CALL_MS: i64 = 60_000;

impl Call {
    /// Whether the history lists this call: anything still going, or a finished
    /// call of at least [`MIN_LISTED_CALL_MS`] that either two people joined or
    /// something happened in. `left_behind` is that something from outside the
    /// events (a canvas placement, a transcript); a screen share counts by itself.
    pub fn is_listed(&self, bots: &HashSet<UserId>, left_behind: bool) -> bool {
        self.ended_at.is_none() || self.is_long() && (left_behind || !self.is_quiet_solo(bots))
    }

    /// Whether only something left behind would list this finished call.
    pub fn needs_a_trace(&self, bots: &HashSet<UserId>) -> bool {
        self.ended_at.is_some() && self.is_long() && self.is_quiet_solo(bots)
    }

    fn is_long(&self) -> bool {
        self.ended_at
            .is_some_and(|end| end - self.started_at >= MIN_LISTED_CALL_MS)
    }

    /// No more than one person ever joined, and no screen was shared. A bot is no
    /// second person: someone alone with the music is still alone.
    fn is_quiet_solo(&self, bots: &HashSet<UserId>) -> bool {
        let shared = self
            .events
            .iter()
            .any(|e| e.kind == VoiceEventKind::ShareStarted);
        let mut people = self
            .events
            .iter()
            .map(|e| e.user_id)
            .filter(|id| !bots.contains(id));
        let first = people.next();
        !shared && people.all(|id| Some(id) == first)
    }
}

/// A leave followed by the same person's join within this long is a
/// connection coming back (a new LiveKit session), not someone leaving.
pub const RECONNECT_GRACE_MS: i64 = 10_000;

/// `events` without each quick leave-and-rejoin pair by one person.
fn without_reconnects(events: &[VoiceEvent]) -> Vec<VoiceEvent> {
    let mut dropped = vec![false; events.len()];
    for (i, left) in events.iter().enumerate() {
        if left.kind != VoiceEventKind::Left || dropped[i] {
            continue;
        }
        let back = events[i + 1..]
            .iter()
            .take_while(|e| e.at - left.at <= RECONNECT_GRACE_MS)
            .position(|e| {
                e.user_id == left.user_id
                    && matches!(e.kind, VoiceEventKind::Joined | VoiceEventKind::Left)
            });
        if let Some(offset) = back {
            let j = i + 1 + offset;
            if events[j].kind == VoiceEventKind::Joined {
                dropped[i] = true;
                dropped[j] = true;
            }
        }
    }
    let mut keep = dropped.into_iter();
    events
        .iter()
        .filter(|_| !keep.next().unwrap_or(false))
        .copied()
        .collect()
}

/// When the call going on now began: `earliest_join` of those connected, moved back through each
/// recorded stay (oldest first in `events`) that reaches it.
///
/// Only a join with its own leave counts. A leave can go unrecorded, and its join would then
/// stretch every later call.
pub fn began_at<'a>(events: impl IntoIterator<Item = &'a VoiceEvent>, earliest_join: i64) -> i64 {
    let mut joined: HashMap<UserId, i64> = HashMap::new();
    let mut stays = Vec::new();
    for event in events {
        match event.kind {
            VoiceEventKind::Joined => {
                joined.insert(event.user_id, event.at);
            }
            VoiceEventKind::Left => {
                stays.extend(joined.remove(&event.user_id).map(|from| (from, event.at)));
            }
            VoiceEventKind::ShareStarted | VoiceEventKind::ShareStopped => {}
        }
    }
    let mut began = earliest_join;
    for &(from, left) in stays.iter().rev() {
        if left + RECONNECT_GRACE_MS < began {
            break;
        }
        began = began.min(from);
    }
    began
}

/// The calls in `events` (oldest first), newest call first. `present` is
/// who LiveKit says is in the room now: a call still open at the end is
/// ongoing only if one of them is still in it, and otherwise ended at its
/// last event, which is what closes a call a missed leave left open.
pub fn segment(events: &[VoiceEvent], present: &HashSet<UserId>) -> Vec<Call> {
    let events = &without_reconnects(events);
    let mut calls = Vec::new();
    let mut inside: HashSet<UserId> = HashSet::new();
    let mut sharing: HashSet<UserId> = HashSet::new();
    let mut current: Option<Call> = None;
    for event in events {
        let changed = match event.kind {
            VoiceEventKind::Joined => inside.insert(event.user_id),
            VoiceEventKind::Left => {
                sharing.remove(&event.user_id);
                inside.remove(&event.user_id)
            }
            VoiceEventKind::ShareStarted => {
                inside.contains(&event.user_id) && sharing.insert(event.user_id)
            }
            VoiceEventKind::ShareStopped => sharing.remove(&event.user_id),
        };
        if !changed {
            continue;
        }
        let call = current.get_or_insert_with(|| Call {
            started_at: event.at,
            ended_at: None,
            events: Vec::new(),
        });
        call.events.push(*event);
        if inside.is_empty() {
            let mut done = current.take().expect("a call was just filled");
            done.ended_at = Some(event.at);
            calls.push(done);
        }
    }
    if let Some(mut open) = current {
        if !inside.iter().any(|user| present.contains(user)) {
            open.ended_at = open.events.last().map(|e| e.at);
        }
        calls.push(open);
    }
    calls.reverse();
    calls
}

#[cfg(test)]
mod tests {
    use super::*;
    use uuid::Uuid;

    fn user(n: u128) -> UserId {
        UserId(Uuid::from_u128(n))
    }

    fn ev(at: i64, who: u128, kind: VoiceEventKind) -> VoiceEvent {
        VoiceEvent {
            at,
            user_id: user(who),
            kind,
        }
    }

    use VoiceEventKind::*;

    const M: i64 = 60_000;

    #[test]
    fn a_call_runs_from_the_first_join_to_the_last_leave() {
        let events = [
            ev(10 * M, 1, Joined),
            ev(20 * M, 2, Joined),
            ev(30 * M, 1, Left),
            ev(40 * M, 2, Left),
            ev(100 * M, 1, Joined),
            ev(110 * M, 1, Left),
        ];
        let calls = segment(&events, &HashSet::new());
        assert_eq!(calls.len(), 2);
        assert_eq!(
            (calls[0].started_at, calls[0].ended_at),
            (100 * M, Some(110 * M))
        );
        assert_eq!(
            (calls[1].started_at, calls[1].ended_at),
            (10 * M, Some(40 * M))
        );
        assert_eq!(calls[1].events.len(), 4);
    }

    #[test]
    fn a_leave_and_rejoin_within_seconds_is_a_reconnect_not_two_events() {
        let events = [
            ev(0, 1, Joined),
            ev(60_000, 1, Left),
            ev(61_000, 1, Joined),
            ev(120_000, 1, ShareStarted),
            ev(130_000, 1, Left),
            ev(131_000, 1, Joined),
            ev(200_000, 1, Left),
        ];
        let calls = segment(&events, &HashSet::new());
        assert_eq!(calls.len(), 1, "a reconnect does not split the call");
        let kinds: Vec<_> = calls[0].events.iter().map(|e| e.kind).collect();
        assert_eq!(kinds, [Joined, ShareStarted, Left]);
    }

    #[test]
    fn a_rejoin_after_a_real_gap_still_counts() {
        let gap = RECONNECT_GRACE_MS + 1;
        let events = [
            ev(0, 1, Joined),
            ev(1000, 2, Joined),
            ev(2000, 1, Left),
            ev(2000 + gap, 1, Joined),
        ];
        let calls = segment(&events, &HashSet::from([user(1)]));
        let kinds: Vec<_> = calls[0].events.iter().map(|e| e.kind).collect();
        assert_eq!(kinds, [Joined, Joined, Left, Joined]);
    }

    #[test]
    fn duplicates_and_strays_change_nothing() {
        let events = [
            ev(5, 3, Left),
            ev(6, 3, ShareStarted),
            ev(10, 1, Joined),
            ev(11, 1, Joined),
            ev(12, 1, ShareStarted),
            ev(13, 1, ShareStarted),
            ev(20, 1, Left),
            ev(21, 1, Left),
        ];
        let calls = segment(&events, &HashSet::new());
        assert_eq!(calls.len(), 1);
        let kinds: Vec<_> = calls[0].events.iter().map(|e| e.kind).collect();
        assert_eq!(kinds, [Joined, ShareStarted, Left]);
    }

    #[test]
    fn a_drop_in_under_a_minute_is_not_listed_but_a_call_in_progress_is() {
        let minute = MIN_LISTED_CALL_MS;
        let events = [
            ev(0, 1, Joined),
            ev(minute - 1, 1, Left),
            ev(10 * minute, 1, Joined),
            ev(11 * minute, 1, Left),
            ev(20 * minute, 2, Joined),
        ];
        let calls = segment(&events, &HashSet::from([user(2)]));
        let listed: Vec<_> = calls
            .iter()
            .map(|c| c.is_listed(&HashSet::new(), true))
            .collect();
        assert_eq!(listed, [true, true, false], "newest first");
    }

    fn only_call(events: &[VoiceEvent]) -> Call {
        segment(events, &HashSet::new()).remove(0)
    }

    #[test]
    fn a_finished_call_only_one_person_joined_is_not_listed_however_long() {
        let call = only_call(&[
            ev(0, 1, Joined),
            ev(50 * M, 1, Left),
            ev(50 * M + 1, 1, Joined),
            ev(90 * M, 1, Left),
        ]);
        assert!(!call.is_listed(&HashSet::new(), false));
    }

    #[test]
    fn a_solo_call_with_a_share_or_something_left_behind_is_listed() {
        let shared = only_call(&[ev(0, 1, Joined), ev(M, 1, ShareStarted), ev(5 * M, 1, Left)]);
        assert!(shared.is_listed(&HashSet::new(), false));
        let drew = only_call(&[ev(0, 1, Joined), ev(5 * M, 1, Left)]);
        assert!(drew.is_listed(&HashSet::new(), true));
    }

    #[test]
    fn a_call_two_people_joined_is_listed_even_if_they_never_overlapped_long() {
        let call = only_call(&[
            ev(0, 1, Joined),
            ev(M, 2, Joined),
            ev(M + 1, 2, Left),
            ev(3 * M, 1, Left),
        ]);
        assert!(call.is_listed(&HashSet::new(), false));
    }

    #[test]
    fn a_bot_is_no_second_person_but_its_stream_counts() {
        let bots = HashSet::from([user(9)]);
        let music = only_call(&[
            ev(0, 1, Joined),
            ev(M, 9, Joined),
            ev(9 * M, 1, Left),
            ev(9 * M + 1, 9, Left),
        ]);
        assert!(!music.is_listed(&bots, false));
        assert!(music.needs_a_trace(&bots));
        let film = only_call(&[
            ev(0, 9, Joined),
            ev(1, 1, Joined),
            ev(M, 9, ShareStarted),
            ev(9 * M, 1, Left),
            ev(9 * M + 1, 9, Left),
        ]);
        assert!(film.is_listed(&bots, false));
        let pair = only_call(&[
            ev(0, 9, Joined),
            ev(1, 1, Joined),
            ev(2, 2, Joined),
            ev(9 * M, 1, Left),
            ev(9 * M + 1, 2, Left),
            ev(9 * M + 2, 9, Left),
        ]);
        assert!(pair.is_listed(&bots, false));
    }

    #[test]
    fn a_solo_call_still_going_is_listed() {
        let calls = segment(&[ev(0, 1, Joined)], &HashSet::from([user(1)]));
        assert!(calls[0].is_listed(&HashSet::new(), false));
    }

    #[test]
    fn a_call_began_with_the_first_of_the_stays_that_overlap() {
        let events = [
            ev(M, 1, Joined),
            ev(2 * M, 1, Left),
            ev(10 * M, 1, Joined),
            ev(20 * M, 2, Joined),
            ev(25 * M, 1, Left),
            ev(40 * M, 2, Left),
        ];
        assert_eq!(began_at(&events, 30 * M), 10 * M);
        assert_eq!(began_at(&events, 40 * M + RECONNECT_GRACE_MS), 10 * M);
        let after = 40 * M + RECONNECT_GRACE_MS + 1;
        assert_eq!(began_at(&events, after), after);
    }

    #[test]
    fn a_join_with_no_leave_of_its_own_never_moves_a_calls_start() {
        let events = [
            ev(0, 1, Joined),
            ev(M, 2, Joined),
            ev(50 * M, 2, Joined),
            ev(60 * M, 2, Left),
        ];
        assert_eq!(began_at(&events, 55 * M), 50 * M);
    }

    #[test]
    fn an_open_call_is_ongoing_only_while_someone_is_really_there() {
        let events = [ev(10, 1, Joined), ev(20, 2, Joined)];
        let live = HashSet::from([user(2)]);
        assert_eq!(segment(&events, &live)[0].ended_at, None);
        let calls = segment(&events, &HashSet::new());
        assert_eq!(
            calls[0].ended_at,
            Some(20),
            "a missed leave closes it at its last event"
        );
    }
}
