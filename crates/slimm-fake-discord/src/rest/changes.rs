// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What happens in the server after it was made: rules change, history is hidden
//! from the bot, threads are opened and archived.

use std::borrow::Cow;
use std::collections::{HashMap, HashSet};

use serde_json::{Value, json};

use super::{Added, Fake};
use crate::seed::{iso, mix, ms_of};
use crate::world::{Chan, Form};

pub const READ_MESSAGE_HISTORY: u64 = 1 << 16;

/// Who a rule of a channel is about, and the rights it gives and takes.
#[derive(Debug, Clone, Copy)]
pub struct Overwrite {
    pub target: u64,
    pub is_person: bool,
    pub allow: u64,
    pub deny: u64,
}

struct Opened {
    chan: Chan,
    archived_ms: Option<u64>,
    is_locked: bool,
}

#[derive(Default)]
pub(super) struct Changes {
    rules: HashMap<u64, Vec<Overwrite>>,
    everyone: Option<u64>,
    /// Fields of the server, and lists of its, that say something else now.
    guild: HashMap<String, Value>,
    role_rights: HashMap<u64, u64>,
    role_colours: HashMap<u64, u32>,
    /// The bot is an administrator until this says otherwise.
    bot_roles: Option<Vec<u64>>,
    member_roles: HashMap<u64, Vec<u64>>,
    /// The pictures people chose for this server alone.
    member_pictures: HashMap<u64, String>,
    /// Until when people are timed out.
    timeouts: HashMap<u64, u64>,
    /// Channels whose history the bot asks for in vain.
    blind: HashSet<u64>,
    /// Channels that hide their history after so many more answers.
    blind_after: HashMap<u64, u64>,
    /// After so many more pages of a channel, so many are empty for no reason.
    empty: HashMap<u64, (u64, u64)>,
    threads: Vec<Opened>,
    /// Who is in a private thread now, where that changed.
    in_threads: HashMap<u64, Vec<u64>>,
    /// Fields of messages that say something else now.
    messages: HashMap<u64, Value>,
    pub places: super::places::Places,
    pub people: super::people::Moves,
}

impl Fake {
    pub(super) fn changes(&self) -> std::sync::MutexGuard<'_, Changes> {
        self.0.changes.lock().expect("no panic holds this")
    }

    pub fn set_rules(&self, channel: u64, rules: &[Overwrite]) {
        self.changes().rules.insert(channel, rules.to_vec());
    }

    /// Replaces fields of any message, old ones as well.
    pub fn change(&self, message: u64, fields: Value) {
        let mut changes = self.changes();
        let known = changes.messages.entry(message).or_insert_with(|| json!({}));
        for (name, value) in fields.as_object().expect("fields by name") {
            known[name] = value.clone();
        }
    }

    /// An edit: Discord says when it was.
    pub fn rewrite(&self, message: u64, mut fields: Value) {
        fields["edited_timestamp"] = json!(iso(crate::cdn::now_secs() * 1000));
        self.change(message, fields);
    }

    pub(super) fn as_it_is_now(&self, id: Option<u64>, message: &mut Value) {
        let fields = id.and_then(|id| self.changes().messages.get(&id).cloned());
        for (name, value) in fields.iter().filter_map(Value::as_object).flatten() {
            message[name] = value.clone();
        }
        if self.faults().read(|plan| plan.no_content) {
            message["content"] = json!("");
            for part in ["attachments", "embeds", "components"] {
                message[part] = json!([]);
            }
            let fields = message.as_object_mut().expect("a message has fields");
            fields.remove("poll");
        }
    }

    /// Replaces a field of the server, such as `emojis`, or a list such as `soundboard-sounds`.
    pub fn set_guild(&self, name: &str, value: Value) {
        self.changes().guild.insert(name.to_owned(), value);
    }

    pub(super) fn guild_list(&self, name: &str) -> Option<Value> {
        self.changes().guild.get(name).cloned()
    }

    pub fn set_everyone(&self, rights: u64) {
        self.changes().everyone = Some(rights);
    }

    pub fn set_role(&self, role: u64, rights: u64) {
        self.changes().role_rights.insert(role, rights);
    }

    pub fn set_role_colour(&self, role: u64, colour: u32) {
        self.changes().role_colours.insert(role, colour);
    }

    pub fn set_member_roles(&self, user: u64, roles: &[u64]) {
        self.changes().member_roles.insert(user, roles.to_vec());
    }

    pub fn set_member_picture(&self, user: u64, hash: &str) {
        self.changes().member_pictures.insert(user, hash.to_owned());
    }

    /// Times somebody out until `until` in epoch milliseconds; 0 lets them speak again.
    pub fn set_timeout(&self, user: u64, until: u64) {
        self.changes().timeouts.insert(user, until);
    }

    /// Takes Read Message History from everybody but administrators, who the bot is not any more.
    pub fn hide_history(&self, channel: u64) {
        let rule = Overwrite {
            target: self.world().guild,
            is_person: false,
            allow: 0,
            deny: READ_MESSAGE_HISTORY,
        };
        let mut changes = self.changes();
        changes.bot_roles = Some(vec![self.world().roles[1]]);
        changes.rules.entry(channel).or_default().push(rule);
        changes.blind.insert(channel);
    }

    /// The same after `answers` more pages of the channel.
    pub fn hide_history_after(&self, channel: u64, answers: u64) {
        self.changes().blind_after.insert(channel, answers);
    }

    /// After `answers` more pages of the channel the next `times` are empty for no reason.
    pub fn answer_nothing(&self, channel: u64, answers: u64, times: u64) {
        self.changes().empty.insert(channel, (answers, times));
    }

    pub(super) fn answers_nothing(&self, channel: u64) -> bool {
        let mut changes = self.changes();
        match changes.empty.get_mut(&channel) {
            Some((0, 0)) | None => false,
            Some((0, times)) => {
                *times -= 1;
                true
            }
            Some((answers, _)) => {
                *answers -= 1;
                false
            }
        }
    }

    pub(super) fn a_page_was_asked(&self, channel: u64) {
        let is_time = {
            let mut changes = self.changes();
            let left = changes.blind_after.get_mut(&channel);
            left.is_some_and(|left| {
                *left = left.saturating_sub(1);
                *left == 0
            }) && changes.blind_after.remove(&channel).is_some()
        };
        if is_time {
            self.hide_history(channel);
        }
    }

    /// Everybody reads it again, the bot included.
    pub fn show_history(&self, channel: u64) {
        let mut changes = self.changes();
        changes.blind.remove(&channel);
        changes.rules.remove(&channel);
    }

    pub(super) fn is_blind(&self, chan: &Chan) -> bool {
        let blind = &self.changes().blind;
        blind.contains(&chan.id) || chan.parent.is_some_and(|parent| blind.contains(&parent))
    }

    /// Opens a thread on a message, or without one as a post of a forum is.
    pub fn open_thread(&self, parent: u64, on: Option<u64>, name: &str) -> u64 {
        let mut changes = self.changes();
        let id = on.unwrap_or_else(|| self.new_id());
        changes.threads.push(Opened {
            chan: Chan {
                id,
                kind: 11,
                name: name.to_owned(),
                parent: Some(parent),
                position: 0,
                size: 0,
                start_ms: ms_of(id),
                step_ms: 2,
                form: if on.is_some() {
                    Form::FromMessage
                } else {
                    Form::Post
                },
                archived: false,
            },
            archived_ms: None,
            is_locked: false,
        });
        id
    }

    /// Opens a private thread with these people in it.
    pub fn open_private(&self, parent: u64, name: &str, people: &[u64]) -> u64 {
        let id = self.open_thread(parent, None, name);
        let mut changes = self.changes();
        let opened = changes.threads.last_mut().expect("just opened");
        (opened.chan.kind, opened.chan.form) = (12, Form::Private);
        changes.in_threads.insert(id, people.to_vec());
        id
    }

    /// Lets people into a private thread and takes out everybody else.
    pub fn set_thread_members(&self, thread: u64, people: &[u64]) {
        self.changes().in_threads.insert(thread, people.to_vec());
    }

    /// Who is in a thread, in the order of their numbers.
    pub fn thread_members(&self, thread: u64) -> Vec<u64> {
        let people = &self.world().people;
        let changed = self.changes().in_threads.get(&thread).cloned();
        let mut found = changed.unwrap_or_else(|| {
            let some = (0..4).map(|n| mix(&[thread, 77, n]) % people.count);
            let some = some.filter(|n| !people.has_left(*n));
            some.map(|n| people.id(n)).collect()
        });
        found.sort_unstable();
        found.dedup();
        found
    }

    pub fn lock(&self, thread: u64) {
        let mut changes = self.changes();
        let opened = changes.threads.iter_mut().find(|t| t.chan.id == thread);
        opened.expect("only opened threads are locked").is_locked = true;
    }

    pub fn archive(&self, thread: u64) {
        let now = crate::cdn::now_secs() * 1000;
        let mut changes = self.changes();
        let opened = changes.threads.iter_mut().find(|t| t.chan.id == thread);
        opened.expect("only opened threads").archived_ms = Some(now);
    }

    /// None once it is deleted, or for a thread the channel it is in.
    pub(super) fn chan(&self, id: u64) -> Option<Cow<'_, Chan>> {
        let changes = self.changes();
        let found = if let Some(chan) = self.world().channel(id) {
            Cow::Borrowed(chan)
        } else if let Some(made) = changes.places.made(id) {
            Cow::Owned(made.clone())
        } else {
            let opened = changes.threads.iter().find(|t| t.chan.id == id)?;
            Cow::Owned(opened.chan.clone())
        };
        (!changes.places.is_removed(&found)).then_some(found)
    }

    pub(super) fn is_removed_channel(&self, chan: &Chan) -> bool {
        self.changes().places.is_removed(chan)
    }

    /// Threads opened since, with their messages: when each was archived and how Discord shows it.
    pub(super) fn opened(&self) -> Vec<(Chan, Option<u64>, Value)> {
        let changes = self.changes();
        let shown = changes.threads.iter().map(|opened| {
            let said = self.added(opened.chan.id);
            let value = opened_json(self, opened, &said);
            (opened.chan.clone(), opened.archived_ms, value)
        });
        shown.collect()
    }

    /// The rules of a channel and the roles of the server as they are now.
    pub(super) fn change_channel(&self, value: &mut Value, channel: u64) {
        let pins = self.moved_pins(channel).into_iter();
        if let Some(at) = pins.map(|(at, _)| at).max() {
            value["last_pin_timestamp"] = json!(iso(at));
        }
        let changes = self.changes();
        changes.places.change(value, channel);
        if let Some(rules) = changes.rules.get(&channel) {
            value["permission_overwrites"] = rules
                .iter()
                .map(|rule| {
                    json!({ "id": rule.target.to_string(), "type": u8::from(rule.is_person),
                        "allow": rule.allow.to_string(), "deny": rule.deny.to_string() })
                })
                .collect();
        }
    }

    pub(super) fn change_guild(&self, value: &mut Value) {
        let changes = self.changes();
        for name in ["emojis", "stickers"] {
            if let Some(list) = changes.guild.get(name) {
                value[name] = list.clone();
            }
        }
        if let Some(rights) = changes.everyone {
            value["roles"][0]["permissions"] = json!(rights.to_string());
        }
        for role in value["roles"].as_array_mut().into_iter().flatten() {
            let Some(id) = role["id"].as_str().and_then(|id| id.parse::<u64>().ok()) else {
                continue;
            };
            if let Some(rights) = changes.role_rights.get(&id) {
                role["permissions"] = json!(rights.to_string());
            }
            if let Some(colour) = changes.role_colours.get(&id) {
                role["color"] = json!(colour);
                role["colors"]["primary_color"] = json!(colour);
            }
        }
    }

    pub(super) fn change_member(&self, value: &mut Value, user: u64) {
        let changes = self.changes();
        if let Some(until) = changes.timeouts.get(&user) {
            let until = (*until > 0).then(|| iso(*until));
            value["communication_disabled_until"] = json!(until);
        }
        if let Some(nick) = changes.people.nick_of(user) {
            value["nick"] = json!(nick);
        }
        let is_bot = user == self.world().people.id(1);
        let roles = match changes.member_roles.get(&user) {
            Some(roles) => Some(roles.clone()),
            None if is_bot => Some(
                changes
                    .bot_roles
                    .clone()
                    .unwrap_or_else(|| vec![self.world().roles[0]]),
            ),
            None => None,
        };
        if let Some(roles) = roles {
            value["roles"] = roles.iter().map(u64::to_string).collect();
        }
        if let Some(hash) = changes.member_pictures.get(&user) {
            value["avatar"] = json!(hash);
        }
    }
}

fn opened_json(fake: &Fake, opened: &Opened, said: &[Added]) -> Value {
    let chan = &opened.chan;
    let archived_at = opened.archived_ms.unwrap_or_else(|| ms_of(chan.id));
    json!({
        "id": chan.id.to_string(), "type": chan.kind, "guild_id": fake.world().guild.to_string(),
        "parent_id": chan.parent.map(|p| p.to_string()), "name": chan.name,
        "owner_id": fake.world().people.id(2).to_string(),
        "last_message_id": said.last().map(|a| a.id.to_string()),
        "message_count": said.len(), "total_message_sent": said.len(), "member_count": 1,
        "rate_limit_per_user": 0, "flags": 0,
        "thread_metadata": {
            "archived": opened.archived_ms.is_some(), "locked": opened.is_locked, "auto_archive_duration": 1440,
            "archive_timestamp": iso(archived_at), "create_timestamp": iso(ms_of(chan.id)),
        },
    })
}
