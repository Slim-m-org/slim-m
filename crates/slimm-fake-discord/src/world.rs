// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The made-up server: which channels there are, how long each history is, and
//! which id every message slot has.

use std::collections::HashMap;

use crate::people::People;
use crate::seed::{mix, ms_of, snowflake};

/// History runs from the start of 2017 to the end of 2025.
const FIRST_MS: u64 = 1_483_228_800_000;
const LAST_MS: u64 = 1_767_139_200_000;

#[derive(Debug, Clone, Copy)]
pub struct Spec {
    pub seed: u64,
    /// Message slots over the whole server; about one in a hundred is deleted.
    pub messages: u64,
    pub people: u64,
    /// The part of all messages that the largest channel holds.
    pub biggest: f64,
    /// One thread per this many slots of a text channel.
    pub threads_every: u64,
    /// Off leaves only plain text and replies, for speed runs of the text path.
    pub files: bool,
    /// Text channels beside those of [`LAYOUT`], each as large as a small one there.
    pub more: u64,
}

impl Default for Spec {
    fn default() -> Self {
        Self {
            seed: 1,
            messages: 5_000,
            people: 200,
            biggest: 0.28,
            threads_every: 150,
            files: true,
            more: 0,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Form {
    /// Not a thread.
    Channel,
    /// Hangs off a message that is still there.
    FromMessage,
    /// Hangs off a message that was deleted.
    FromDeleted,
    /// Started without a message; the parent holds a "started a thread" line.
    Bare,
    /// Private, so it never hangs off a message.
    Private,
    /// A post of a forum or media channel: its first message has its own id.
    Post,
}

#[derive(Debug, Clone)]
pub struct Chan {
    pub id: u64,
    pub kind: u8,
    pub name: String,
    pub parent: Option<u64>,
    pub position: u64,
    /// Message slots, deleted ones included.
    pub size: u64,
    pub start_ms: u64,
    pub step_ms: u64,
    pub form: Form,
    pub archived: bool,
}

impl Chan {
    pub fn is_thread(&self) -> bool {
        self.form != Form::Channel
    }
}

pub struct World {
    pub spec: Spec,
    pub guild: u64,
    pub people: People,
    pub channels: Vec<Chan>,
    pub roles: Vec<u64>,
    pub emoji: Vec<u64>,
    pub stickers: Vec<u64>,
    by_id: HashMap<u64, usize>,
}

/// Kind, name, category (by place in the list) and weight in the message count.
const LAYOUT: [(u8, &str, Option<usize>, u64); 25] = [
    (4, "Information", None, 0),
    (4, "Community ✨", None, 0),
    (4, "Voice Rooms", None, 0),
    (4, "Staff", None, 0),
    (0, "rules", Some(0), 1),
    (5, "announcements", Some(0), 4),
    (0, "general", Some(1), 0),
    (0, "off-topic", Some(1), 60),
    (0, "memes-and-pictures", Some(1), 40),
    (0, "日本語", Some(1), 20),
    (0, "help", Some(1), 50),
    (15, "questions", Some(1), 40),
    (16, "showcase", Some(1), 10),
    (0, "bots-and-commands", Some(1), 30),
    (0, "age-restricted", Some(1), 5),
    (0, "empty", Some(1), 0),
    (2, "Lounge", Some(2), 6),
    (2, "Gaming", Some(2), 3),
    (13, "Town Hall", Some(2), 1),
    (0, "mods-only", Some(3), 12),
    (0, "mod-log", Some(3), 25),
    (14, "hub", None, 0),
    (0, "archive-2017", None, 18),
    (
        0,
        "archive-2018-a-name-as-long-as-discord-lets-a-channel-have-which-is-one-hundred-characters-in-all-ok",
        None,
        9,
    ),
    (0, "archive-2019", None, 7),
];
const BIGGEST: &str = "general";

impl World {
    pub fn new(spec: Spec) -> Self {
        let people = People {
            seed: spec.seed,
            count: spec.people.max(10),
        };
        let id = |kind: u64, n: u64| {
            snowflake(
                FIRST_MS - 1_000_000_000 + n * 1000,
                mix(&[spec.seed, kind, n]),
            )
        };
        let guild = snowflake(FIRST_MS - 2_000_000_000, mix(&[spec.seed, 10]));
        let mut world = Self {
            spec,
            guild,
            people,
            channels: Vec::new(),
            roles: (0..12).map(|n| id(11, n)).collect(),
            emoji: (0..30).map(|n| id(12, n)).collect(),
            stickers: (0..6).map(|n| id(13, n)).collect(),
            by_id: HashMap::new(),
        };
        world.add_channels(&id);
        world.add_threads();
        world.by_id = world
            .channels
            .iter()
            .enumerate()
            .map(|(at, c)| (c.id, at))
            .collect();
        world
    }

    fn add_channels(&mut self, id: &dyn Fn(u64, u64) -> u64) {
        let total = self.spec.messages;
        let biggest = (total as f64 * self.spec.biggest) as u64;
        // Threads and posts hold about a fifth of what is said.
        let rest = (total - biggest) * 8 / 10;
        let weights: u64 = LAYOUT
            .iter()
            .filter(|l| l.0 != 15 && l.0 != 16)
            .map(|l| l.3)
            .sum::<u64>()
            + self.spec.more * 7;
        for (n, (kind, name, category, weight)) in LAYOUT.iter().enumerate() {
            let size = match *kind {
                4 | 14 | 15 | 16 => 0,
                _ if *name == BIGGEST => biggest,
                _ => rest * weight / weights,
            };
            let span = LAST_MS - FIRST_MS;
            self.channels.push(Chan {
                id: id(14, n as u64),
                kind: *kind,
                name: (*name).to_owned(),
                parent: category.map(|at| self.channels[at].id),
                position: n as u64,
                size,
                start_ms: FIRST_MS,
                step_ms: (span / size.max(1)).max(2),
                form: Form::Channel,
                archived: false,
            });
        }
        for n in 0..self.spec.more {
            let size = rest * 7 / weights;
            self.channels.push(Chan {
                id: id(15, n),
                kind: 0,
                name: format!("room-{}", n + 1),
                parent: Some(self.channels[1].id),
                position: LAYOUT.len() as u64 + n,
                size,
                start_ms: FIRST_MS,
                step_ms: ((LAST_MS - FIRST_MS) / size.max(1)).max(2),
                form: Form::Channel,
                archived: false,
            });
        }
    }

    fn add_threads(&mut self) {
        let every = self.spec.threads_every.max(10);
        let mut threads = Vec::new();
        for chan in &self.channels {
            match chan.kind {
                0 | 5 => {
                    for n in (every / 2..chan.size).step_by(every as usize) {
                        threads.push(self.thread_at(chan, n));
                    }
                }
                15 | 16 => {
                    let posts = (self.spec.messages / 5 / 25).max(3) / u64::from(chan.kind - 14);
                    let step = (LAST_MS - FIRST_MS) / posts;
                    for n in 0..posts {
                        threads.push(self.post_at(chan, n, step));
                    }
                }
                _ => {}
            }
        }
        self.channels.extend(threads);
    }

    fn thread_at(&self, parent: &Chan, n: u64) -> Chan {
        let roll = mix(&[self.spec.seed, 20, parent.id, n]);
        let form = match roll % 10 {
            0..=4 => Form::FromMessage,
            5 | 6 => Form::FromDeleted,
            7 | 8 => Form::Bare,
            _ => Form::Private,
        };
        let slot = self.id_at(parent, n);
        let id = match form {
            Form::FromMessage | Form::FromDeleted => slot,
            _ => slot - (1 << 22) * 3,
        };
        Chan {
            id,
            kind: match (form, parent.kind) {
                (Form::Private, _) => 12,
                (_, 5) => 10,
                _ => 11,
            },
            name: format!("thread about {}", crate::text::word(roll)),
            parent: Some(parent.id),
            position: 0,
            size: if roll % 400 == 1 {
                1500
            } else {
                2 + (roll >> 8) % 24
            },
            start_ms: ms_of(id) + 1,
            step_ms: 45_000,
            form,
            archived: !roll.is_multiple_of(7),
        }
    }

    fn post_at(&self, parent: &Chan, n: u64, step: u64) -> Chan {
        let roll = mix(&[self.spec.seed, 21, parent.id, n]);
        let id = snowflake(FIRST_MS + n * step + 5000, roll);
        Chan {
            id,
            kind: 11,
            name: format!(
                "How do I {} the {}?",
                crate::text::word(roll),
                crate::text::word(roll >> 9)
            ),
            parent: Some(parent.id),
            position: 0,
            size: 1 + (roll >> 8) % 40,
            start_ms: ms_of(id),
            step_ms: 90_000,
            form: Form::Post,
            archived: !roll.is_multiple_of(5),
        }
    }

    pub fn channel(&self, id: u64) -> Option<&Chan> {
        self.by_id.get(&id).map(|at| &self.channels[*at])
    }

    /// The thread that hangs off, or was announced by, the message in slot `n`.
    pub fn thread_of_slot(&self, chan: &Chan, n: u64) -> Option<&Chan> {
        let every = self.spec.threads_every.max(10);
        if chan.is_thread() || !matches!(chan.kind, 0 | 5) || n % every != every / 2 {
            return None;
        }
        let id = self.id_at(chan, n);
        self.channel(id)
            .or_else(|| self.channel(id - (1 << 22) * 3))
            .filter(|t| t.is_thread())
    }

    /// Strictly rising with `n`.
    pub fn id_at(&self, chan: &Chan, n: u64) -> u64 {
        if n == 0 && chan.form == Form::Post {
            return chan.id;
        }
        let roll = mix(&[self.spec.seed, 5, chan.id, n]);
        let ms = chan.start_ms + n * chan.step_ms + roll % (chan.step_ms / 2).max(1);
        snowflake(ms.max(ms_of(chan.id) + u64::from(n > 0)), roll >> 20)
    }

    /// The highest slot whose id is under `id`.
    pub fn slot_below(&self, chan: &Chan, id: u64) -> Option<u64> {
        if chan.size == 0 {
            return None;
        }
        let ms = ms_of(id);
        let guess = ms.saturating_sub(chan.start_ms) / chan.step_ms + 1;
        let mut n = guess.min(chan.size - 1);
        while self.id_at(chan, n) >= id {
            n = n.checked_sub(1)?;
        }
        Some(n)
    }

    /// Whether slot `n` was deleted before anybody came to copy it.
    pub fn is_deleted(&self, chan: &Chan, n: u64) -> bool {
        if let Some(thread) = self.thread_of_slot(chan, n) {
            return matches!(thread.form, Form::FromDeleted | Form::Private);
        }
        n > 0 && mix(&[self.spec.seed, 6, chan.id, n]).is_multiple_of(97)
    }

    /// Every message id of a channel that is not deleted, oldest first.
    pub fn ids<'a>(&'a self, chan: &'a Chan) -> impl Iterator<Item = u64> + 'a {
        (0..chan.size)
            .filter(|n| !self.is_deleted(chan, *n))
            .map(|n| self.id_at(chan, n))
    }

    pub fn threads(&self) -> impl Iterator<Item = &Chan> {
        self.channels.iter().filter(|c| c.is_thread())
    }
}
