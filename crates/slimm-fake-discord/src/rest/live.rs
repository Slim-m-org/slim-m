// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What people do in the server while somebody listens: every step changes what
//! REST answers and says so on the gateway, as Discord does.

use std::collections::HashMap;

use serde_json::{Value, json};

use super::webhooks::Webhook;
use super::{Added, Fake, is_id};
use crate::seed::{iso, mix, snowflake};

#[derive(Default)]
pub(super) struct Live {
    clock: u64,
    /// Messages somebody touched, as they are now.
    messages: HashMap<u64, Value>,
    reactors: HashMap<(u64, String), Vec<u64>>,
    pub pinned_at: HashMap<u64, u64>,
    pub webhooks: Vec<Webhook>,
    pub uploads: HashMap<u64, Vec<u8>>,
}

/// `name:id` for the server's own, else the character itself.
fn key_of(emoji: &Value) -> String {
    let name = emoji["name"].as_str().unwrap_or("");
    match emoji["id"].as_str() {
        Some(id) => format!("{name}:{id}"),
        None => name.to_owned(),
    }
}

fn emoji_of(key: &str) -> Value {
    match key.split_once(':') {
        Some((name, id)) => json!({ "id": id, "name": name, "animated": false }),
        None => json!({ "id": null, "name": key }),
    }
}

impl Fake {
    pub(super) fn live(&self) -> std::sync::MutexGuard<'_, Live> {
        self.0.live.lock().expect("no panic holds this")
    }

    /// Now, and always later than the last time it was asked.
    pub(super) fn tick(&self) -> u64 {
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH);
        let now = now.map_or(0, |d| u64::try_from(d.as_millis()).unwrap_or(0));
        let now = self.stopped_ms().unwrap_or(now);
        let mut live = self.live();
        live.clock = now.max(live.clock + 1);
        live.clock
    }

    pub fn new_id(&self) -> u64 {
        let ms = self.tick();
        snowflake(ms, mix(&[ms]))
    }

    /// Says something on the gateway.
    pub fn tell(&self, name: &'static str, mut data: Value) {
        data["guild_id"] = json!(self.world().guild.to_string());
        self.log().send((name, data));
    }

    /// A message as it is now, with addresses that work now.
    pub(super) fn present(&self, value: Value) -> Value {
        let id = value["id"].as_str().and_then(|id| id.parse::<u64>().ok());
        let touched = id.and_then(|id| self.live().messages.get(&id).cloned());
        let mut value = touched.unwrap_or(value);
        self.as_it_is_now(id, &mut value);
        let channel = value["channel_id"].as_str().unwrap_or("0").to_owned();
        for file in value["attachments"].as_array_mut().into_iter().flatten() {
            let own = file["id"].as_str().zip(file["filename"].as_str());
            if let Some((id, name)) = own {
                // A new signature leaves the path of an address as it was.
                let had = file["url"].as_str().and_then(path_of);
                let path = had.unwrap_or_else(|| {
                    format!("attachments/{channel}/{id}/{}", crate::cdn::escape(name))
                });
                file["url"] = json!(crate::cdn::signed(self.base(), &path));
            }
        }
        value
    }

    /// Changes a message without a word on the gateway.
    pub fn touch(
        &self,
        (channel, id): (u64, u64),
        change: impl FnOnce(&mut Value),
    ) -> Option<Value> {
        let mut value = self.message(channel, id)?;
        change(&mut value);
        self.live().messages.insert(id, value.clone());
        Some(value)
    }

    /// A message as a reader sees it now.
    pub fn message(&self, channel: u64, id: u64) -> Option<Value> {
        let chan = self.chan(channel)?;
        super::channel::find(self, &chan, id)
    }

    pub fn message_now(&self, channel: u64, id: u64) -> Option<Value> {
        self.message(channel, id)
    }

    /// Every message of a channel as a reader sees it now, oldest first.
    pub fn messages(&self, channel: u64) -> Vec<Value> {
        let Some(chan) = self.chan(channel) else {
            return Vec::new();
        };
        let ids = self.visible(&chan);
        let found = ids.into_iter();
        found
            .filter_map(|id| super::channel::find(self, &chan, id))
            .collect()
    }

    pub(super) fn add(&self, channel: u64, mut value: Value) -> Value {
        let mut added = self.0.added.lock().expect("no panic holds this");
        let id = self.new_id();
        value["id"] = json!(id.to_string());
        value["channel_id"] = json!(channel.to_string());
        value["timestamp"] = json!(iso(crate::seed::ms_of(id)));
        let list = added.entry(channel).or_default();
        list.push(Added {
            id,
            value: value.clone(),
        });
        // Told under the lock, so that the gateway names messages in the order of their ids.
        self.tell("MESSAGE_CREATE", value.clone());
        value
    }

    /// Person `who` writes; `parts` are the fields a plain message does not have.
    pub fn post(&self, channel: u64, who: u64, parts: Value) -> u64 {
        let mut value = plain(self.world().people.user(who));
        value["member"] = self.member_now(who);
        for (name, part) in parts.as_object().into_iter().flatten() {
            value[name] = part.clone();
        }
        let value = self.add(channel, value);
        value["id"].as_str().map_or(0, |id| id.parse().unwrap_or(0))
    }

    /// Their roles and nickname, as an event carries them.
    pub(super) fn member_now(&self, who: u64) -> Value {
        let world = self.world();
        let mut member = world.people.member(who, &world.roles);
        self.change_member(&mut member, world.people.id(who));
        if let Some(member) = member.as_object_mut() {
            member.remove("user");
        }
        member
    }

    /// Rewrites a message as its author.
    pub fn say_anew(&self, channel: u64, id: u64, content: &str) {
        let now = iso(self.tick());
        let value = self.touch((channel, id), |value| {
            value["content"] = json!(content);
            value["edited_timestamp"] = json!(now);
        });
        self.tell("MESSAGE_UPDATE", value.expect("a message to rewrite"));
    }

    pub fn delete_many(&self, channel: u64, ids: &[u64]) {
        let mut deleted = self.0.deleted.lock().expect("no panic holds this");
        deleted.extend(ids);
        drop(deleted);
        let ids: Vec<String> = ids.iter().map(u64::to_string).collect();
        let gone = json!({ "ids": ids, "channel_id": channel.to_string() });
        self.tell("MESSAGE_DELETE_BULK", gone);
    }

    /// Everybody who reacted with `emoji`, by their Discord id.
    pub fn reactors(&self, channel: u64, id: u64, emoji: &str) -> Vec<u64> {
        if let Some(known) = self.live().reactors.get(&(id, emoji.to_owned())) {
            return known.clone();
        }
        let message = self.message(channel, id).unwrap_or_default();
        let reactions = message["reactions"].as_array().into_iter().flatten();
        let found = reactions
            .into_iter()
            .find(|r| key_of(&r["emoji"]) == emoji || r["emoji"]["name"] == emoji);
        let count = found.and_then(|r| r["count"].as_u64()).unwrap_or(0);
        let people = &self.world().people;
        (0..count.min(people.count)).map(|n| people.id(n)).collect()
    }

    fn set_reactors(&self, (channel, id): (u64, u64), emoji: &str, who: Vec<u64>) {
        let me = self.world().people.id(1);
        let key = (id, emoji.to_owned());
        self.live().reactors.insert(key, who.clone());
        self.touch((channel, id), |value| {
            let mut all = match value["reactions"].take() {
                Value::Array(all) => all,
                _ => Vec::new(),
            };
            let at = all.iter().position(|r| key_of(&r["emoji"]) == emoji);
            let now = json!({ "emoji": emoji_of(emoji), "count": who.len(), "me": who.contains(&me),
                "count_details": { "normal": who.len(), "burst": 0 }, "burst_colors": [], "me_burst": false });
            match (at, who.is_empty()) {
                (Some(at), true) => drop(all.remove(at)),
                (Some(at), false) => all[at] = now,
                (None, true) => {}
                (None, false) => all.push(now),
            }
            if let (Some(fields), true) = (value.as_object_mut(), all.is_empty()) {
                fields.remove("reactions");
            } else {
                value["reactions"] = json!(all);
            }
        });
    }

    /// `user` reacts, or with `is_on` false takes it back; `emoji` is a character or `name:id`.
    pub fn react(&self, at: (u64, u64), user: u64, emoji: &str, is_on: bool) {
        let mut who = self.reactors(at.0, at.1, emoji);
        if who.contains(&user) == is_on {
            return;
        }
        match is_on {
            true => who.push(user),
            false => who.retain(|other| *other != user),
        }
        self.set_reactors(at, emoji, who);
        let name = match is_on {
            true => "MESSAGE_REACTION_ADD",
            false => "MESSAGE_REACTION_REMOVE",
        };
        let said = json!({ "user_id": user.to_string(), "channel_id": at.0.to_string(),
            "message_id": at.1.to_string(), "emoji": emoji_of(emoji), "burst": false, "type": 0 });
        self.tell(name, said);
    }

    /// A moderator takes every reaction off, or every one with `emoji`.
    pub fn clear_reactions(&self, at: (u64, u64), emoji: Option<&str>) {
        let message = self.message(at.0, at.1).unwrap_or_default();
        let all = message["reactions"].as_array().into_iter().flatten();
        let keys: Vec<String> = all.map(|r| key_of(&r["emoji"])).collect();
        for key in keys.iter().filter(|key| emoji.is_none_or(|e| e == *key)) {
            self.set_reactors(at, key, Vec::new());
        }
        let mut said = json!({ "channel_id": at.0.to_string(), "message_id": at.1.to_string() });
        match emoji {
            Some(emoji) => {
                said["emoji"] = emoji_of(emoji);
                self.tell("MESSAGE_REACTION_REMOVE_EMOJI", said);
            }
            None => self.tell("MESSAGE_REACTION_REMOVE_ALL", said),
        }
    }

    pub fn pin(&self, channel: u64, id: u64) {
        self.set_pin(channel, id, true);
    }

    pub fn set_pin(&self, channel: u64, id: u64, is_on: bool) {
        let now = self.tick();
        let value = self.touch((channel, id), |value| value["pinned"] = json!(is_on));
        self.live().pinned_at.insert(id, now);
        let said = json!({ "channel_id": channel.to_string(), "last_pin_timestamp": iso(now) });
        self.tell("CHANNEL_PINS_UPDATE", said);
        self.tell("MESSAGE_UPDATE", value.expect("a message to pin"));
    }

    /// Whether a pin was set or taken off since the world was made.
    pub(super) fn has_moved_pin(&self, id: u64) -> bool {
        self.live().pinned_at.contains_key(&id)
    }

    pub(super) fn moved_pins(&self, channel: u64) -> Vec<(u64, u64)> {
        let live = self.live();
        let here = |id: &u64| {
            let message = live.messages.get(id);
            message.is_some_and(|m| m["pinned"] == true && is_id(&m["channel_id"], channel))
        };
        let pins = live.pinned_at.iter().filter(|(id, _)| here(id));
        pins.map(|(id, at)| (*at, *id)).collect()
    }

    /// Says what a channel is like now: call it after changing its rules.
    pub fn announce_channel(&self, channel: u64) {
        if let Some(value) = super::guild::channel_now(self, channel) {
            let is_thread = value["thread_metadata"].is_object();
            self.tell(
                if is_thread {
                    "THREAD_UPDATE"
                } else {
                    "CHANNEL_UPDATE"
                },
                value,
            );
        }
    }

    /// Says what a role may do now.
    pub fn announce_role(&self, role: u64) {
        let guild = super::guild::guild_now(self);
        let roles = guild["roles"].as_array().into_iter().flatten();
        let found = roles.into_iter().find(|r| is_id(&r["id"], role));
        let role = found.cloned().expect("a role of this server");
        self.tell("GUILD_ROLE_UPDATE", json!({ "role": role }));
    }

    /// Says which roles and which nickname person `who` has now.
    pub fn announce_member(&self, who: u64) {
        let mut member = self.member_now(who);
        member["user"] = self.world().people.user(who);
        self.tell("GUILD_MEMBER_UPDATE", member);
    }
}

pub(super) fn plain(author: Value) -> Value {
    json!({
        "type": 0, "author": author, "content": "", "edited_timestamp": null, "tts": false,
        "mention_everyone": false, "mentions": [], "mention_roles": [], "attachments": [],
        "embeds": [], "components": [], "pinned": false, "flags": 0,
    })
}

/// The path of a file's address in the file store, without its signature.
fn path_of(address: &str) -> Option<String> {
    let path = address.split_once("/cdn/")?.1;
    let path = path.split_once('?').map_or(path, |(path, _)| path);
    Some(path.to_owned())
}
