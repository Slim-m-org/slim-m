// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's channels and threads as rows of slim-m, in the order Discord shows them.

use std::collections::{BTreeMap, HashMap, HashSet};

use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound_space::{Channel, Guild, Place, Rule};
use slimm_discord::permissions::to_slim;
use slimm_discord::reach::Reach;

use super::book::Book;
use super::job::{Job, note};
use super::privates;
use crate::arrange::Arrange as _;
use crate::limits::MAX_NAME_CHARS;
use crate::permissions::Permissions;
use crate::permissions::names::names_of;
use crate::store::discord_import::{
    ChannelRow, ChannelState, NewChannelRow, Note, POWERS, TOPIC_MAX, written_at,
};

const MOST_USERS: i64 = 99;
const LONGEST_SLOW_MODE: i64 = 21_600;

pub(super) fn cut(text: &str, most: usize) -> String {
    text.chars().take(most).collect()
}

/// A topic in names and no ids, as long as one may be here.
pub(super) fn topic_of(topic: &str, book: &Book, names: &HashMap<Snowflake, String>) -> String {
    cut(&book.plain(topic, names), TOPIC_MAX)
}

pub(super) fn name_of(name: &str, fallback: &str) -> String {
    let name = cut(name.trim(), MAX_NAME_CHARS);
    if crate::hidden_chars::draws_nothing(&name) {
        fallback.to_owned()
    } else {
        name
    }
}

pub(super) fn chosen(job: &Job, channel: Snowflake) -> bool {
    job.options
        .channels
        .as_ref()
        .is_none_or(|list| list.contains(&channel))
}

#[derive(Default)]
pub(super) struct Layout {
    pub categories: Vec<NewChannelRow>,
    pub channels: Vec<NewChannelRow>,
    pub known: Vec<ChannelRow>,
    pub notes: Vec<Note>,
}

fn rule_set(rules: &[Rule]) -> HashSet<(bool, u64, u64, u64)> {
    rules
        .iter()
        .map(|r| (r.is_role, r.target.0, r.allow, r.deny))
        .collect()
}

impl Layout {
    pub fn new(
        job: &Job,
        guild: &Guild,
        channels: &[Channel],
        (threads, left_out): (&[Channel], &HashSet<Snowflake>),
    ) -> Self {
        let reach = Reach::of(guild);
        let mut layout = Self::default();
        let mut categories: Vec<_> = channels
            .iter()
            .filter(|c| c.place == Place::Category)
            .collect();
        categories.arrange_by_key(|c| (c.position, c.id));
        let order: HashMap<Snowflake, usize> = categories
            .iter()
            .enumerate()
            .map(|(n, c)| (c.id, n + 1))
            .collect();
        for (n, category) in categories.iter().enumerate() {
            let row = NewChannelRow {
                position: n as i64,
                rules: reach.rules_for_readers(&category.rules),
                ..layout.row(job, category)
            };
            layout.categories.push(row);
        }
        let mut rest: Vec<_> = channels
            .iter()
            .filter(|c| c.place != Place::Category)
            .collect();
        // Discord shows channels without a category first, and voice below text.
        rest.arrange_by_key(|c| {
            let category = c.parent.and_then(|p| order.get(&p)).copied().unwrap_or(0);
            (category, c.place == Place::Voice, c.position, c.id)
        });
        for (n, channel) in rest.iter().enumerate() {
            layout.channel(job, channels, (channel, &reach), n as i64);
        }
        // Before the threads, which go by their channel.
        for row in &mut layout.channels {
            row.only_mentions = guild.only_mentions;
        }
        layout.threads(job, threads, left_out);
        layout
    }

    /// Puts the topics into slim-m's words, once it is known which channels are here.
    pub fn write_topics(&mut self, book: &Book, names: &HashMap<Snowflake, String>) {
        for row in &mut self.channels {
            let Some(topic) = &mut row.topic else {
                continue;
            };
            if book.plain(topic, names).chars().count() > TOPIC_MAX {
                let why = "longer than 256 characters; the whole is kept beside it";
                self.notes.push(note("topic_cut", &row.name, why));
            }
            *topic = topic_of(topic, book, names);
        }
    }

    /// A role with a right of power is given by hand, but everyone and single people would just have it.
    fn note_rule_rights(&mut self, job: &Job, channel: &Channel) {
        let of = |is_role: bool| {
            let rules = channel.rules.iter();
            let rules =
                rules.filter(|r| r.is_role == is_role && (!is_role || r.target == job.guild));
            let allowed = rules.fold(0, |all, rule| all | rule.allow);
            Permissions::from_bits(to_slim(allowed, 0)).intersect(POWERS)
        };
        let held = [("everyone", of(true)), ("single people", of(false))];
        let held = held
            .iter()
            .filter(|(_, powers)| *powers != Permissions::NONE);
        let said: Vec<String> = held
            .map(|(whom, powers)| format!("not given to {whom}: {}", names_of(*powers).join(", ")))
            .collect();
        if !said.is_empty() {
            self.notes
                .push(note("rule_rights", &channel.name, &said.join("; ")));
        }
    }

    fn row(&mut self, job: &Job, channel: &Channel) -> NewChannelRow {
        if channel.name.trim().chars().count() > MAX_NAME_CHARS {
            let detail = format!("the name is cut to {MAX_NAME_CHARS} characters");
            self.notes.push(note("name_cut", &channel.name, &detail));
        }
        self.note_rule_rights(job, channel);
        NewChannelRow {
            id: channel.id.imported_uuid(Kind::Channel, &job.key),
            name: name_of(&channel.name, "unnamed"),
            kind: if channel.place == Place::Voice {
                "voice"
            } else {
                "text"
            },
            topic: channel.topic.clone(),
            category: channel
                .parent
                .map(|p| p.imported_uuid(Kind::Channel, &job.key)),
            slow_mode: channel.slow_mode.clamp(0, LONGEST_SLOW_MODE),
            user_limit: channel.user_limit.clamp(0, MOST_USERS),
            created_at: written_at(channel.id),
            ..NewChannelRow::default()
        }
    }

    fn known(&mut self, job: &Job, channel: &Channel, state: ChannelState) {
        let is_here = !matches!(state, ChannelState::Skipped);
        self.known.push(ChannelRow {
            snowflake: channel.id,
            channel_id: is_here
                .then(|| crate::ids::ChannelId(channel.id.imported_uuid(Kind::Channel, &job.key))),
            parent: channel.parent,
            kind: channel.kind,
            name: channel.name.clone(),
            state,
            expected: channel.said as i64,
            top: channel
                .last_message
                .filter(|_| channel.place != Place::Forum),
            before: None,
            copied: 0,
            revived_at: None,
            given_up: false,
            reopened: false,
        });
    }

    /// Here everybody who sees a channel reads all of it, so its rules let in who does both there.
    fn channel(
        &mut self,
        job: &Job,
        all: &[Channel],
        (channel, reach): (&Channel, &Reach),
        position: i64,
    ) {
        if channel.place == Place::None || !chosen(job, channel.id) {
            let why = if channel.place == Place::None {
                "slim-m has no such channel"
            } else {
                "not chosen"
            };
            self.notes
                .push(note("channel_left_out", &channel.name, why));
            self.known(job, channel, ChannelState::Skipped);
            return;
        }
        let parent = channel.parent.and_then(|p| all.iter().find(|c| c.id == p));
        let is_same = parent.is_some_and(|p| rule_set(&p.rules) == rule_set(&channel.rules));
        let row = NewChannelRow {
            position,
            synced: is_same,
            rules: reach.rules_for_readers(&channel.rules),
            ..self.row(job, channel)
        };
        self.channels.push(row);
        self.known(job, channel, ChannelState::Waiting);
        for (applies, kind, detail) in [
            (
                reach.hides_history(&channel.rules),
                "history_hidden",
                "somebody sees it on Discord but not its history; they do not see it here, where whoever does reads all of it",
            ),
            (
                channel.age_restricted,
                "age_restricted",
                "slim-m has no age gate; anybody who sees the channel reads it",
            ),
            (
                channel.kind == 5,
                "announcement",
                "is an ordinary channel here; nobody can follow it",
            ),
            (
                channel.kind == 13,
                "stage",
                "is an ordinary voice channel here",
            ),
            (
                channel.place == Place::Forum,
                "forum",
                "is a channel with one message and one thread per post",
            ),
            (
                roles_disagree(&channel.rules, job.guild),
                "role_rules",
                "one role allows what another denies: here the deny wins",
            ),
        ] {
            if applies {
                self.notes.push(note(kind, &channel.name, detail));
            }
        }
    }

    fn threads(&mut self, job: &Job, threads: &[Channel], left_out: &HashSet<Snowflake>) {
        let taken: HashMap<_, _> = self
            .channels
            .iter()
            .map(|c| (c.id, c.name.clone()))
            .collect();
        let mut stay: BTreeMap<&str, usize> = BTreeMap::new();
        for thread in threads {
            let parent = thread
                .parent
                .map(|p| p.imported_uuid(Kind::Channel, &job.key));
            let Some(parent) = parent.and_then(|p| taken.get(&p)) else {
                continue;
            };
            if left_out.contains(&thread.id) {
                *stay.entry(parent).or_default() += 1;
                self.known(job, thread, ChannelState::Skipped);
                continue;
            }
            let row = self.row(job, thread);
            self.channels.push(NewChannelRow {
                is_thread: !thread.is_private,
                private: privates::of(job, thread),
                category: None,
                ..row
            });
            self.known(job, thread, ChannelState::Waiting);
        }
        for (channel, count) in stay {
            self.notes
                .push(privates::note_left_out(job, channel, count));
        }
    }
}

/// Whether somebody with two roles would be let in on Discord and kept out here.
fn roles_disagree(rules: &[Rule], everyone: Snowflake) -> bool {
    let roles = || rules.iter().filter(|r| r.is_role && r.target != everyone);
    let bits = |pick: fn(&Rule) -> u64| roles().fold(0, |all, rule| all | to_slim(pick(rule), 0));
    bits(|r| r.allow) & bits(|r| r.deny) != 0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_topic_shows_names_and_no_ids() {
        let mut book = Book::default();
        book.people.insert(Snowflake(1), "Ann".to_owned());
        book.roles.insert(Snowflake(2), "Team [A]".to_owned());
        let names = HashMap::from([(Snowflake(3), "rules".to_owned())]);
        let topic = "<@1> and <@!9> of <@&2>: <#3>, <#8>, <:hi:7>, <t:1700000000:R>, </play:6>";
        let shown = "@Ann and @somebody of @Team [A]: #rules, #unknown channel, :hi:, 2023-11-14 22:13 UTC, /play";
        assert_eq!(topic_of(topic, &book, &names), shown);
    }

    #[test]
    fn only_a_deny_and_an_allow_of_the_same_right_disagree() {
        let rule = |target, allow, deny| Rule {
            is_role: true,
            target: Snowflake(target),
            allow,
            deny,
        };
        assert!(roles_disagree(
            &[rule(2, 1 << 11, 0), rule(3, 0, 1 << 11)],
            Snowflake(1)
        ));
        assert!(!roles_disagree(
            &[rule(2, 1 << 11, 0), rule(1, 0, 1 << 11)],
            Snowflake(1)
        ));
        assert!(!roles_disagree(
            &[rule(2, 1 << 11, 0), rule(3, 0, 1 << 10)],
            Snowflake(1)
        ));
    }
}
