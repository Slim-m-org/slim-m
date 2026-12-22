// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What happens in the server after it was made: rules change, history is hidden
//! from the bot, threads are opened and archived.

use std::borrow::Cow;
use std::collections::{HashMap, HashSet};

use serde_json::{Value, json};

use super::{Added, Fake};
use crate::seed::{iso, mix, ms_of, snowflake};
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
}

#[derive(Default)]
pub(super) struct Changes {
    rules: HashMap<u64, Vec<Overwrite>>,
    everyone: Option<u64>,
    /// The bot is an administrator until this says otherwise.
    bot_roles: Option<Vec<u64>>,
    member_roles: HashMap<u64, Vec<u64>>,
    /// Channels whose history the bot asks for in vain.
    blind: HashSet<u64>,
    threads: Vec<Opened>,
}

impl Fake {
    fn changes(&self) -> std::sync::MutexGuard<'_, Changes> {
        self.0.changes.lock().expect("no panic holds this")
    }

    pub fn set_rules(&self, channel: u64, rules: &[Overwrite]) {
        self.changes().rules.insert(channel, rules.to_vec());
    }

    pub fn set_everyone(&self, rights: u64) {
        self.changes().everyone = Some(rights);
    }

    pub fn set_member_roles(&self, user: u64, roles: &[u64]) {
        self.changes().member_roles.insert(user, roles.to_vec());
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
        let ms = crate::cdn::now_secs() * 1000;
        let mut changes = self.changes();
        let id = on.unwrap_or_else(|| snowflake(ms, mix(&[parent, changes.threads.len() as u64])));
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
        });
        id
    }

    pub fn archive(&self, thread: u64) {
        let now = crate::cdn::now_secs() * 1000;
        let mut changes = self.changes();
        let opened = changes.threads.iter_mut().find(|t| t.chan.id == thread);
        opened.expect("only opened threads").archived_ms = Some(now);
    }

    pub(super) fn chan(&self, id: u64) -> Option<Cow<'_, Chan>> {
        if let Some(chan) = self.world().channel(id) {
            return Some(Cow::Borrowed(chan));
        }
        let changes = self.changes();
        let opened = changes.threads.iter().find(|t| t.chan.id == id)?;
        Some(Cow::Owned(opened.chan.clone()))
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
        if let Some(rules) = self.changes().rules.get(&channel) {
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
        if let Some(rights) = self.changes().everyone {
            value["roles"][0]["permissions"] = json!(rights.to_string());
        }
    }

    pub(super) fn change_member(&self, value: &mut Value, user: u64) {
        let changes = self.changes();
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
            "archived": opened.archived_ms.is_some(), "locked": false, "auto_archive_duration": 1440,
            "archive_timestamp": iso(archived_at), "create_timestamp": iso(ms_of(chan.id)),
        },
    })
}
