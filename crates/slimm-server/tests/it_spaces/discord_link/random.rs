// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Things happen on both sides in no order while the link dies again and again. In the end
//! both sides have to say the same, field by field, except for what had to stay on one side.
//!
//! What decides whether something may cross (rights, directions, timeouts, bans) only moves
//! while nothing is on its way: only then is there one right answer for every message.
//!
//! `LINK_EVENTS`, `LINK_SEED` and `LINK_KILL_EVERY` make a run longer, other or harder.

mod changes;
mod compare;
mod marks;
mod steps;

use std::time::{Duration, Instant};

use slimm_fake_discord::seed::mix;
use slimm_fake_discord::{Limits, Spec};
use slimm_server::discord::import::SourceConfig;
use uuid::Uuid;

use super::world::{Linked, Member};

const CHANNELS: [&str; 5] = [
    "general",
    "off-topic",
    "bots-and-commands",
    "empty",
    "archive-2019",
];
const EMOJI: [&str; 3] = ["\u{1f44d}", "\u{1f389}", "\u{2764}\u{fe0f}"];
/// People there who have an account here as well.
const LINKED: [(u64, &str); 2] = [(6, "cat"), (8, "dan")];

fn setting(name: &str, or: u64) -> u64 {
    let set = std::env::var(name).ok();
    set.and_then(|set| set.parse().ok()).unwrap_or(or)
}

struct Dice {
    seed: u64,
    thrown: u64,
}

impl Dice {
    fn below(&mut self, most: usize) -> usize {
        self.thrown += 1;
        (mix(&[self.seed, self.thrown]) % most as u64) as usize
    }

    fn coin(&mut self) -> bool {
        self.below(2) == 0
    }
}

/// Which way a channel is open, and why not the other.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Doors {
    Open,
    OnlyIn,
    OnlyOut,
    Off,
    HiddenThere,
    HiddenHere,
}

impl Doors {
    const ALL: [Self; 6] = [
        Self::Open,
        Self::OnlyIn,
        Self::OnlyOut,
        Self::Off,
        Self::HiddenThere,
        Self::HiddenHere,
    ];

    /// Whether what is said there comes here.
    fn lets_in(self) -> bool {
        matches!(self, Self::Open | Self::OnlyIn | Self::HiddenHere)
    }

    /// Whether what is said here goes there.
    fn lets_out(self) -> bool {
        matches!(self, Self::Open | Self::OnlyOut | Self::HiddenThere)
    }

    /// Only an administrator speaks in it from here.
    fn is_hidden(self) -> bool {
        matches!(self, Self::HiddenThere | Self::HiddenHere)
    }
}

/// A channel or thread on both sides.
struct Place {
    there: u64,
    here: Uuid,
    /// The channel a thread is in; its doors are the thread's as well.
    head: Option<usize>,
    doors: Doors,
}

/// What keeps somebody with an account on both sides from speaking.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Bar {
    Free,
    TimedOutThere,
    TimedOutHere,
    BannedThere,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Who {
    /// By their place in Discord's list; no account here.
    There(u64),
    /// Another bridge, with news of its own.
    Bridge,
    /// By their place in `people`.
    Here(usize),
    /// By their place in `LINKED`.
    Both(usize),
}

/// One message as it has to be on both sides.
#[derive(Debug, Clone)]
struct Said {
    place: usize,
    who: Who,
    is_from_there: bool,
    /// Whether it may be on the other side.
    has_crossed: bool,
    here: Uuid,
    /// Its number there; for one from here it is looked up.
    there: Option<u64>,
    text: String,
    /// What the other side has to show: an edit can have stayed where it was made.
    text_across: String,
    /// What a webhook has to call the author there.
    name: String,
    file: Option<(String, i64)>,
    answers: Option<usize>,
    has_thread: bool,
    /// Messages of a later time come after those of an earlier one on both sides.
    time: usize,
    at: Instant,
    is_gone: bool,
    /// Who reacted, by emoji: people there and members here.
    from_there: Vec<(u64, usize)>,
    from_here: Vec<(usize, usize)>,
    is_pinned: bool,
    /// The author's name whenever an edit made it several messages there. The new ones come after
    /// what was said since.
    grown_as: Vec<String>,
    /// It got shorter since everything was last at rest.
    was_cut: bool,
}

struct Play {
    link: Linked,
    dice: Dice,
    /// Members of this side alone; the last is the administrator.
    people: Vec<Member>,
    linked: Vec<Member>,
    bars: Vec<Bar>,
    nicks: Vec<String>,
    said: Vec<Said>,
    places: Vec<Place>,
    /// What another bridge brought back, which is there and must not come here.
    copies: Vec<(usize, u64)>,
    /// Old messages that were all deleted there at once.
    cleared: Vec<u64>,
    /// Discord forgot the session since everything was last at rest, so what is far back may not be
    /// looked at again, which design.md names as a limit.
    has_gap: bool,
    /// Something was put on a message far back since everything there was last heard.
    is_far_marked: bool,
    /// A channel to tell by that everything before was heard.
    marks: u64,
    time: usize,
}

impl Play {
    async fn new(prefix: &str, seed: u64) -> Self {
        let spec = Spec {
            messages: 900,
            biggest: 0.5,
            people: 40,
            files: false,
            ..Spec::default()
        };
        // Discord's own limits, only that a minute there takes three seconds.
        let limits = Limits {
            speed: 20.0,
            ..Limits::default()
        };
        let mut link = Linked::copied_with(prefix, spec, limits).await;
        link.reach(SourceConfig {
            arrivals: Some((10.0, 40.0)),
            ..link.side.config.clone()
        });
        let mut linked = Vec::new();
        let mut nicks = Vec::new();
        for (who, name) in LINKED {
            let number = link.fake().world().people.id(who);
            linked.push(link.member(name, Some(number)).await);
            let nick = format!("{name} there");
            link.fake().set_nick(who, Some(&nick));
            nicks.push(nick);
        }
        link.begin().await;
        let people = vec![
            link.member("ann", None).await,
            link.member("ben", None).await,
            link.keeper().await,
        ];
        let marks = link.fake().make_channel(0, "marks", None);
        let mut places = Vec::new();
        for name in CHANNELS {
            let there = link.channel(name);
            places.push(Place {
                there,
                here: link.here(there).await,
                head: None,
                doors: Doors::Open,
            });
        }
        let mut play = Self {
            link,
            dice: Dice { seed, thrown: 0 },
            people,
            linked,
            bars: vec![Bar::Free; LINKED.len()],
            nicks,
            said: Vec::new(),
            places,
            copies: Vec::new(),
            cleared: Vec::new(),
            has_gap: false,
            is_far_marked: false,
            marks,
            time: 0,
        };
        for (who, _) in LINKED {
            play.link.fake().announce_member(who);
        }
        play.calm().await;
        play
    }

    fn doors(&self, place: usize) -> Doors {
        self.places[self.places[place].head.unwrap_or(place)].doors
    }

    fn keeper(&self) -> &Member {
        self.people.last().expect("there is an administrator")
    }

    fn member(&self, who: Who) -> &Member {
        match who {
            Who::Here(n) => &self.people[n],
            Who::Both(n) => &self.linked[n],
            Who::There(_) | Who::Bridge => unreachable!("nobody of this side"),
        }
    }

    fn bar(&self, who: Who) -> Bar {
        match who {
            Who::Both(n) => self.bars[n],
            _ => Bar::Free,
        }
    }

    /// Everything that was said is where it belongs, and what comes now is later. The second
    /// look is waited for as well, because it judges by what is allowed when it comes along.
    async fn calm(&mut self) {
        self.link.heard(self.marks).await;
        self.link.settled().await;
        self.link.swept().await;
        self.link.settled().await;
        self.time += 1;
        (self.has_gap, self.is_far_marked) = (false, false);
        self.said.iter_mut().for_each(|said| said.was_cut = false);
    }

    /// The first part of a message there, when it is known by now.
    async fn there(&self, n: usize) -> Option<u64> {
        match self.said[n].there {
            Some(there) => Some(there),
            None => self.parts(n).await.first().copied(),
        }
    }

    /// The numbers of the messages there that one from here became.
    async fn parts(&self, n: usize) -> Vec<u64> {
        let found: Vec<Option<i64>> = sqlx::query_scalar(
            "SELECT snowflake FROM discord_link_messages
              WHERE message_id = ? AND state = 'sent' AND is_leaving = 0 ORDER BY part",
        )
        .bind(self.said[n].here)
        .fetch_all(&self.link.side.pool)
        .await
        .unwrap();
        found.into_iter().flatten().map(|id| id as u64).collect()
    }

    async fn is_here(&self, n: usize) -> bool {
        self.link.words(self.said[n].here).await.is_some()
    }

    /// One that is not deleted and fits, mostly one of the last.
    fn pick(&mut self, fits: impl Fn(&Self, &Said) -> bool) -> Option<usize> {
        let open: Vec<usize> = (0..self.said.len())
            .filter(|n| !self.said[*n].is_gone && fits(self, &self.said[*n]))
            .collect();
        let near = match self.dice.below(3) {
            0 => open.len(),
            _ => open.len().min(8),
        };
        let back = self.dice.below(near.max(1));
        open.len().checked_sub(back + 1).map(|at| open[at])
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn both_sides_say_the_same_after_anything() {
    let events = setting("LINK_EVENTS", 120);
    // It waits for a real database and real sockets, so its clock cannot be stopped.
    let most = Duration::from_secs(600 + events);
    let done = tokio::time::timeout(most, play(events as usize)).await;
    done.expect("the two sides never came to rest");
}

async fn play(events: usize) {
    let seed = setting("LINK_SEED", 7);
    let mut play = Play::new("link-random", seed).await;
    let kill_every = setting("LINK_KILL_EVERY", 20) as usize;
    play.link.fake().faults().change(|plan| {
        plan.latency_ms = 3;
        plan.answer_ms = 25;
        plan.lose_every = 23;
        plan.error_every = 31;
    });
    for n in 0..events {
        match n {
            _ if n == events / 4 => play.clear_history().await,
            _ if n == events / 2 => play.long_gap(n).await,
            _ if n == events * 3 / 4 => play.release().await,
            _ if n % 12 == 11 => play.change_something(n).await,
            _ => play.step(n).await,
        }
        if play.dice.below(kill_every) == 0 {
            play.kill().await;
        }
        let pause = play.dice.below(12) as u64;
        tokio::time::sleep(Duration::from_millis(pause)).await;
    }
    play.link.fake().faults().change(|plan| {
        plan.lose_every = 0;
        plan.error_every = 0;
    });
    play.calm().await;
    let found = play.differences().await;
    assert!(found.is_empty(), "seed {seed}: {}", found.join("\n"));
    // The slow look finds nothing to change any more, and brings nothing that was left out.
    play.link.compared_again().await;
    let found = play.differences().await;
    let found = found.join("\n");
    assert!(found.is_empty(), "seed {seed}, compared again: {found}");
}
