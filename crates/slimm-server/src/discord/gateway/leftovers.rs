// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Commands, presses and forms that a bot was given and may never have got.
//!
//! The person who used one was told that it is on its way. If the bot's process dies without a
//! goodbye and a new one identifies instead of resuming, the new session gets what the old one
//! still had: everything the bot has neither answered nor said to have seen, by a heartbeat or
//! on resuming. Each is handed on once only, because the bot may have died of it.

use std::collections::{HashMap, VecDeque};
use std::sync::{Mutex, MutexGuard, PoisonError};

use crate::components::INTERACTION_WINDOW_MS;
use crate::hub::Event;
use crate::ids::{InteractionId, UserId};
use crate::store::{InteractionKind, now_ms};

/// How many are kept of one session, and of one bot between two sessions.
const KEPT: usize = 100;

/// Which one this is and since when, for an event that has to arrive.
pub(super) fn asked(event: &Event) -> Option<(InteractionId, i64)> {
    match event {
        Event::InteractionCreated { interaction, .. }
            if interaction.kind != InteractionKind::Autocomplete =>
        {
            Some((interaction.id, interaction.created_at))
        }
        _ => None,
    }
}

/// Whether the token in it still works, so that the bot could answer.
fn is_open(event: &Event, now: i64) -> bool {
    asked(event).is_some_and(|(_, since)| now - since < INTERACTION_WINDOW_MS)
}

struct Given {
    event: Event,
    /// The number of its frame, which the bot names when it has seen it.
    seq: u64,
    private: bool,
    /// Whether an earlier session had it already.
    is_second: bool,
}

/// What one session gave its bot lately.
#[derive(Default)]
pub(super) struct Lately {
    given: VecDeque<Given>,
    seen: u64,
}

impl Lately {
    fn find(&self, event: &Event) -> Option<&Given> {
        let id = asked(event).map(|(id, _)| id)?;
        let mut given = self.given.iter();
        given.find(|one| asked(&one.event).is_some_and(|(other, _)| other == id))
    }

    fn knows(&self, event: &Event) -> bool {
        self.find(event).is_some()
    }

    /// Whether this session has it from an earlier one.
    pub(super) fn was_handed_on(&self, event: &Event) -> bool {
        self.find(event).is_some_and(|one| one.is_second)
    }

    pub(super) fn add(&mut self, event: Event, seq: u64, private: bool) {
        let now = now_ms();
        self.given.retain(|one| is_open(&one.event, now));
        if self.given.len() >= KEPT {
            self.given.pop_front();
        }
        self.given.push_back(Given {
            event,
            seq,
            private,
            is_second: false,
        });
    }

    /// That `event` came from an earlier session.
    pub(super) fn is_second(&mut self, event: &Event) {
        let id = asked(event).map(|(id, _)| id);
        for one in &mut self.given {
            one.is_second |= asked(&one.event).map(|(id, _)| id) == id;
        }
    }

    /// The bot says that it has every frame up to `seq`.
    pub(super) fn seen(&mut self, seq: u64) {
        self.seen = self.seen.max(seq);
    }

    /// What the next session is to have.
    fn unseen(self) -> impl Iterator<Item = Left> {
        let seen = self.seen;
        let open = self.given.into_iter();
        open.filter(move |one| one.seq > seen && !one.is_second)
            .map(|one| Left {
                event: one.event,
                private: one.private,
            })
    }
}

struct Left {
    event: Event,
    private: bool,
}

/// What ended sessions left behind, by bot.
#[derive(Default)]
pub(super) struct Leftovers(Mutex<HashMap<UserId, VecDeque<Left>>>);

impl Leftovers {
    fn all(&self) -> MutexGuard<'_, HashMap<UserId, VecDeque<Left>>> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// False when there is nothing to hand on.
    pub(super) fn leave(&self, bot: UserId, session: Lately) -> bool {
        let now = now_ms();
        let mut all = self.all();
        all.retain(|_, theirs| {
            theirs.retain(|one| is_open(&one.event, now));
            !theirs.is_empty()
        });
        let mut left = session.unseen().peekable();
        if left.peek().is_none() {
            return false;
        }
        let theirs = all.entry(bot).or_default();
        theirs.extend(left);
        let over = theirs.len().saturating_sub(KEPT);
        theirs.drain(..over);
        true
    }

    /// What `bot` still has to get in a session that hears of the server's events, or of
    /// private ones. What the session knows already stays for another copy of the bot.
    pub(super) fn take(
        &self,
        bot: UserId,
        (has_guild, has_dms): (bool, bool),
        known: &Lately,
    ) -> Vec<Event> {
        let now = now_ms();
        let mut all = self.all();
        let Some(theirs) = all.remove(&bot) else {
            return Vec::new();
        };
        let open = theirs.into_iter().filter(|one| is_open(&one.event, now));
        let (taken, rest): (Vec<_>, VecDeque<_>) = open.fold(
            (Vec::new(), VecDeque::new()),
            |(mut taken, mut rest), one| {
                let ours = if one.private { has_dms } else { has_guild };
                if ours && !known.knows(&one.event) {
                    taken.push(one.event);
                } else {
                    rest.push_back(one);
                }
                (taken, rest)
            },
        );
        if !rest.is_empty() {
            all.insert(bot, rest);
        }
        taken
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;

    use uuid::Uuid;

    use super::*;
    use crate::ids::ChannelId;
    use crate::store::{Interaction, InteractionInput};

    const BOT: UserId = UserId(Uuid::from_u128(1));
    const BOTH: (bool, bool) = (true, true);

    fn press(minutes_old: i64) -> Event {
        Event::InteractionCreated {
            interaction: Arc::new(Interaction {
                id: InteractionId::generate(),
                wire_id: Uuid::now_v7(),
                bot_id: BOT,
                clicker_id: UserId::generate(),
                channel_id: ChannelId::generate(),
                message_id: None,
                custom_id: String::new(),
                kind: InteractionKind::Button,
                option_id: None,
                created_at: now_ms() - minutes_old * 60_000,
                answered: false,
                rich_forms: false,
                command_kind: None,
            }),
            clicker_display_name: String::new(),
            input: Arc::new(InteractionInput::default()),
        }
    }

    fn given(events: &[Event]) -> Lately {
        let mut lately = Lately::default();
        for (event, seq) in events.iter().zip(1..) {
            lately.add(event.clone(), seq, false);
        }
        lately
    }

    fn ids(events: &[Event]) -> Vec<InteractionId> {
        let ids = events.iter().filter_map(asked).map(|(id, _)| id);
        ids.collect()
    }

    #[test]
    fn what_the_bot_has_seen_is_not_handed_on() {
        let events = [press(0), press(0), press(0)];
        let mut old = given(&events);
        old.seen(2);
        old.seen(1);
        let left = Leftovers::default();
        assert!(left.leave(BOT, old));
        let new = Lately::default();
        assert!(left.take(BOT, (false, true), &new).is_empty());
        assert_eq!(ids(&left.take(BOT, BOTH, &new)), ids(&events[2..]));
        assert!(left.take(BOT, BOTH, &new).is_empty(), "taken once");
    }

    #[test]
    fn it_is_handed_on_once_only() {
        let event = press(0);
        let mut second = given(std::slice::from_ref(&event));
        second.is_second(&event);
        assert!(!Leftovers::default().leave(BOT, second));
    }

    #[test]
    fn what_a_new_session_heard_itself_stays_for_another() {
        let events = [press(0), press(0)];
        let left = Leftovers::default();
        left.leave(BOT, given(&events));
        let new = given(&events[..1]);
        assert_eq!(ids(&left.take(BOT, BOTH, &new)), ids(&events[1..]));
        let third = Lately::default();
        assert_eq!(ids(&left.take(BOT, BOTH, &third)), ids(&events[..1]));
    }

    #[test]
    fn a_token_that_ran_out_is_not_worth_handing_on() {
        let events = [press(16), press(14)];
        let left = Leftovers::default();
        left.leave(BOT, given(&events));
        let new = Lately::default();
        assert_eq!(ids(&left.take(BOT, BOTH, &new)), ids(&events[1..]));
    }

    #[test]
    fn no_bot_leaves_more_than_the_last_hundred() {
        let events: Vec<Event> = (0..KEPT + 5).map(|_| press(0)).collect();
        let left = Leftovers::default();
        left.leave(BOT, given(&events[..KEPT]));
        left.leave(BOT, given(&events[KEPT..]));
        let taken = left.take(BOT, BOTH, &Lately::default());
        assert_eq!(ids(&taken), ids(&events[5..]));
        assert_eq!(given(&events).given.len(), KEPT);
    }
}
