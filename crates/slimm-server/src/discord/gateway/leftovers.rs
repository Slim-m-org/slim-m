// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Commands, presses and forms that a bot was given and may never have got.
//!
//! The person who used one was told that it is on its way. If the bot's process dies without a
//! goodbye and a new one identifies instead of resuming, the new session gets what the old one
//! still had: everything the bot has neither answered nor said to have seen, by a heartbeat or
//! on resuming, in that session or in another one. Each is handed on once only, because the
//! bot may have died of it.

use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use crate::components::{INTERACTION_WINDOW, INTERACTION_WINDOW_MS};
use crate::hub::Event;
use crate::ids::{InteractionId, UserId};
use crate::store::{InteractionKind, now_ms};

/// How many are kept of one session, and of one bot between two sessions.
const KEPT: usize = 100;
/// How many a bot said to have are remembered, so another session does not leave them behind.
const HAD: usize = 2 * KEPT;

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
    asked(event).is_some_and(|(_, since)| is_young(since, now))
}

fn is_young(since: i64, now: i64) -> bool {
    now - since < INTERACTION_WINDOW_MS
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

    /// The bot says that it has every frame up to `seq`; what of these it had not said before.
    pub(super) fn seen(&mut self, seq: u64) -> Vec<Had> {
        let before = self.seen;
        self.seen = before.max(seq);
        let given = self.given.iter();
        let news = given.filter(|one| one.seq > before && one.seq <= seq);
        news.filter_map(|one| asked(&one.event)).collect()
    }
}

/// A command the bot has, and since when it can be answered.
pub(super) type Had = (InteractionId, i64);

/// A session that ends, and the number of the last frame it made.
pub(super) struct Ended<'a> {
    pub(super) id: &'a str,
    pub(super) sent: u64,
}

struct Left {
    event: Event,
    private: bool,
    session: Arc<str>,
    /// The number of its frame there, and of the last frame that session made.
    seq: u64,
    sent: u64,
}

#[derive(Default)]
struct OfBot {
    left: VecDeque<Left>,
    had: VecDeque<Had>,
}

impl OfBot {
    /// The bot has these, so no session of it is to be given them again.
    fn has(&mut self, news: impl IntoIterator<Item = Had>) {
        for (id, since) in news {
            let of_it = |one: &Left| asked(&one.event).is_some_and(|(other, _)| other == id);
            self.left.retain(|one| !of_it(one));
            if self.had.len() >= HAD {
                self.had.pop_front();
            }
            self.had.push_back((id, since));
        }
    }
}

/// What ended sessions left behind, and what the bots said to have, by bot.
#[derive(Default)]
pub(super) struct Leftovers(Mutex<HashMap<UserId, OfBot>>);

impl Leftovers {
    fn all(&self) -> MutexGuard<'_, HashMap<UserId, OfBot>> {
        let now = now_ms();
        let mut all = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        all.retain(|_, theirs| {
            theirs.left.retain(|one| is_open(&one.event, now));
            theirs.had.retain(|(_, since)| is_young(*since, now));
            !theirs.left.is_empty() || !theirs.had.is_empty()
        });
        all
    }

    /// False when there is nothing to hand on.
    pub(super) fn leave(&self, bot: UserId, ended: &Ended<'_>, session: Lately) -> bool {
        let now = now_ms();
        let mut all = self.all();
        let theirs = all.entry(bot).or_default();
        let had = &theirs.had;
        let id: Arc<str> = ended.id.into();
        let seen = session.seen;
        let unseen = session.given.into_iter().filter(|one| {
            let is_had = asked(&one.event).is_none_or(|(id, _)| had.iter().any(|(h, _)| *h == id));
            one.seq > seen && !one.is_second && !is_had && is_open(&one.event, now)
        });
        let left: Vec<Left> = unseen
            .map(|one| Left {
                event: one.event,
                private: one.private,
                session: id.clone(),
                seq: one.seq,
                sent: ended.sent,
            })
            .collect();
        let found = !left.is_empty();
        if found {
            crate::sleep::work::keep_for("bots", INTERACTION_WINDOW);
        }
        theirs.left.extend(left);
        let over = theirs.left.len().saturating_sub(KEPT);
        theirs.left.drain(..over);
        found
    }

    /// The bot left the server. What it was asked before is not for whoever comes back as it.
    pub(super) fn forget(&self, bot: UserId) {
        self.all().remove(&bot);
    }

    /// Another session of `bot` was given these and the bot said that it has them.
    pub(super) fn had(&self, bot: UserId, news: Vec<Had>) {
        if !news.is_empty() {
            self.all().entry(bot).or_default().has(news);
        }
    }

    /// The bot asks to go on with a session that is over, having every frame up to `seen`. A
    /// number that session never reached says nothing about it.
    pub(super) fn had_before_end(&self, bot: UserId, session: &str, seen: u64) {
        let mut all = self.all();
        let Some(theirs) = all.get_mut(&bot) else {
            return;
        };
        let has = theirs
            .left
            .iter()
            .filter(|one| &*one.session == session && one.seq <= seen && seen <= one.sent);
        let has: Vec<Had> = has.filter_map(|one| asked(&one.event)).collect();
        theirs.has(has);
    }

    /// What `bot` still has to get in a session that hears of the server's events, or of
    /// private ones. What the session knows already stays for another copy of the bot.
    pub(super) fn take(
        &self,
        bot: UserId,
        (has_guild, has_dms): (bool, bool),
        known: &Lately,
    ) -> Vec<Event> {
        let mut all = self.all();
        let Some(theirs) = all.get_mut(&bot) else {
            return Vec::new();
        };
        let open = std::mem::take(&mut theirs.left).into_iter();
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
        theirs.left = rest;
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

    /// Leaves as a session of this name that sent nothing after what it was given.
    fn leave(left: &Leftovers, session: &str, lately: Lately) -> bool {
        let sent = lately.given.back().map_or(0, |one| one.seq);
        let ended = Ended { id: session, sent };
        left.leave(BOT, &ended, lately)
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
        assert!(leave(&left, "a", old));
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
        assert!(!leave(&Leftovers::default(), "a", second));
    }

    #[test]
    fn what_a_new_session_heard_itself_stays_for_another() {
        let events = [press(0), press(0)];
        let left = Leftovers::default();
        leave(&left, "a", given(&events));
        let new = given(&events[..1]);
        assert_eq!(ids(&left.take(BOT, BOTH, &new)), ids(&events[1..]));
        let third = Lately::default();
        assert_eq!(ids(&left.take(BOT, BOTH, &third)), ids(&events[..1]));
    }

    #[test]
    fn a_token_that_ran_out_is_not_worth_handing_on() {
        let events = [press(16), press(14)];
        let left = Leftovers::default();
        leave(&left, "a", given(&events));
        let new = Lately::default();
        assert_eq!(ids(&left.take(BOT, BOTH, &new)), ids(&events[1..]));
    }

    #[test]
    fn no_bot_leaves_more_than_the_last_hundred() {
        let events: Vec<Event> = (0..KEPT + 5).map(|_| press(0)).collect();
        let left = Leftovers::default();
        leave(&left, "a", given(&events[..KEPT]));
        leave(&left, "a", given(&events[KEPT..]));
        let taken = left.take(BOT, BOTH, &Lately::default());
        assert_eq!(ids(&taken), ids(&events[5..]));
        assert_eq!(given(&events).given.len(), KEPT);
    }

    #[test]
    fn what_another_session_was_said_to_have_is_not_handed_on() {
        let events = [press(0), press(0), press(0)];
        let left = Leftovers::default();
        leave(&left, "a", given(&events[..2]));
        let mut other = given(&events);
        left.had(BOT, other.seen(1));
        left.had(BOT, other.seen(1));
        let new = Lately::default();
        assert_eq!(ids(&left.take(BOT, BOTH, &new)), ids(&events[1..2]));
        // Said before the session that was given it too came to an end.
        leave(&left, "b", given(&events));
        assert_eq!(ids(&left.take(BOT, BOTH, &new)), ids(&events[1..]));
    }

    #[test]
    fn a_resume_of_an_ended_session_takes_back_what_the_bot_has_of_it() {
        let events = [press(0), press(0), press(0)];
        let left = Leftovers::default();
        leave(&left, "a", given(&events[..2]));
        leave(&left, "b", given(&events[2..]));
        left.had_before_end(BOT, "nobody", 2);
        left.had_before_end(UserId::generate(), "a", 2);
        // More than that session ever sent is a number of some other one.
        left.had_before_end(BOT, "a", 3);
        let all = left.take(BOT, BOTH, &Lately::default());
        assert_eq!(ids(&all), ids(&events));
        leave(&left, "a", given(&events[..2]));
        leave(&left, "b", given(&events[2..]));
        left.had_before_end(BOT, "a", 1);
        let new = Lately::default();
        assert_eq!(ids(&left.take(BOT, BOTH, &new)), ids(&events[1..]));
    }
}
