// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One message, worked out from its channel and slot.

use serde_json::{Value, json};

use crate::parts;
use crate::seed::{iso, mix, ms_of};
use crate::text;
use crate::world::{Chan, Form, World};

const HAS_THREAD: u64 = 1 << 5;
const SUPPRESS_EMBEDS: u64 = 1 << 2;
const VOICE: u64 = 1 << 13;
const SNAPSHOT: u64 = 1 << 14;
const LAYOUT_V2: u64 = 1 << 15;
/// System lines that show up in ordinary channels.
const SYSTEM: [u8; 12] = [1, 4, 5, 6, 7, 8, 9, 12, 24, 27, 32, 36];
const HOOK_NAMES: [&str; 4] = [
    "Deploys",
    "GitHub",
    "Вебхук 🎉",
    "Alerts from the other place",
];

struct Slot<'a> {
    world: &'a World,
    chan: &'a Chan,
    n: u64,
    id: u64,
    roll: u64,
}

/// The message in slot `n`, whether or not it was deleted.
pub fn message(world: &World, base: &str, chan: &Chan, n: u64) -> Value {
    let id = world.id_at(chan, n);
    let roll = mix(&[world.spec.seed, 7, chan.id, n]);
    let slot = Slot {
        world,
        chan,
        n,
        id,
        roll,
    };
    let mut value = slot.plain();
    if let Some(done) = slot.thread_lines(&mut value) {
        return done;
    }
    slot.dress(&mut value, base);
    slot.thread_mark(&mut value);
    value
}

pub fn is_pinned(world: &World, chan: &Chan, n: u64) -> bool {
    n > 0 && mix(&[world.spec.seed, 8, chan.id, n]).is_multiple_of(400)
}

impl Slot<'_> {
    fn plain(&self) -> Value {
        let people = &self.world.people;
        let author = people.author_of(self.roll >> 12);
        json!({
            "id": self.id.to_string(),
            "channel_id": self.chan.id.to_string(),
            "type": 0,
            "author": people.user(author),
            "content": text::content(self.world, self.chan.id, self.n, self.id),
            "timestamp": iso(ms_of(self.id)),
            "edited_timestamp": self.roll.is_multiple_of(23).then(|| iso(ms_of(self.id) + 60_000)),
            "tts": false,
            "mention_everyone": false,
            "mentions": [],
            "mention_roles": [],
            "attachments": [],
            "embeds": [],
            "components": [],
            "pinned": is_pinned(self.world, self.chan, self.n),
            "flags": 0,
        })
    }

    /// Lines that exist because of a thread.
    fn thread_lines(&self, value: &mut Value) -> Option<Value> {
        let chan = self.chan;
        if self.n == 0 && matches!(chan.form, Form::FromMessage | Form::FromDeleted) {
            value["type"] = json!(21);
            value["content"] = json!("");
            value["message_reference"] = json!({
                "type": 0, "channel_id": chan.parent.unwrap_or(0).to_string(),
                "message_id": chan.id.to_string(), "guild_id": self.world.guild.to_string(),
            });
            return Some(value.take());
        }
        let thread = self.world.thread_of_slot(chan, self.n)?;
        if thread.form != Form::Bare {
            return None;
        }
        value["type"] = json!(18);
        value["content"] = json!(thread.name);
        value["message_reference"] = json!({
            "type": 0, "channel_id": thread.id.to_string(), "guild_id": self.world.guild.to_string(),
        });
        Some(value.take())
    }

    fn thread_mark(&self, value: &mut Value) {
        if let Some(thread) = self.world.thread_of_slot(self.chan, self.n) {
            value["flags"] = json!(value["flags"].as_u64().unwrap_or(0) | HAS_THREAD);
            value["thread"] = crate::rest::guild::channel_json(self.world, thread);
        }
    }

    fn dress(&self, value: &mut Value, base: &str) {
        let r = self.roll >> 32;
        let files = self.world.spec.files;
        match r % 200 {
            0..=33 => self.reply(value),
            34..=47 if files => {
                value["attachments"] =
                    parts::attachments(self.world, base, self.chan.id, self.id, r);
                if r.is_multiple_of(3) {
                    value["content"] = json!("");
                }
            }
            48..=55 => value["embeds"] = parts::embeds(r),
            56..=58 => self.sticker(value),
            59 => {
                value["content"] = json!("");
                value["poll"] = parts::poll(self.id, r);
            }
            60 | 61 => self.forward(value, base),
            62..=66 => self.system(value),
            67..=82 => self.webhook(value, r),
            83..=85 => value["components"] = parts::components(),
            86 => {
                value["content"] = json!("");
                value["components"] = parts::components_v2(r);
                value["flags"] = json!(LAYOUT_V2);
            }
            87 if files => {
                value["content"] = json!("");
                value["attachments"] =
                    parts::voice_message(self.world, base, self.chan.id, self.id);
                value["flags"] = json!(VOICE);
            }
            88 => value["flags"] = json!(SUPPRESS_EMBEDS),
            89 => value["field_from_the_future"] = json!({ "a": [1, 2, 3] }),
            _ => {}
        }
        if (r >> 8).is_multiple_of(12) {
            value["reactions"] = parts::reactions(self.world, r >> 8);
        }
    }

    fn reply(&self, value: &mut Value) {
        let back = 1 + (self.roll >> 40) % 60;
        let Some(to) = self.n.checked_sub(back) else {
            return;
        };
        value["type"] = json!(19);
        value["message_reference"] = json!({
            "type": 0,
            "channel_id": self.chan.id.to_string(),
            "message_id": self.world.id_at(self.chan, to).to_string(),
            "guild_id": self.world.guild.to_string(),
        });
        if self.world.is_deleted(self.chan, to) {
            value["referenced_message"] = Value::Null;
        }
    }

    fn sticker(&self, value: &mut Value) {
        let at = (self.roll >> 40) as usize % self.world.stickers.len();
        value["content"] = json!("");
        value["sticker_items"] = json!([{
            "id": self.world.stickers[at].to_string(), "name": format!("sticker {at}"), "format_type": 1,
        }]);
    }

    fn forward(&self, value: &mut Value, base: &str) {
        let r = self.roll >> 40;
        let elsewhere = r.is_multiple_of(3);
        let from = if elsewhere { 77 } else { self.chan.id };
        let of = if elsewhere {
            78
        } else {
            self.world.id_at(self.chan, self.n / 2)
        };
        value["content"] = json!("");
        value["flags"] = json!(SNAPSHOT);
        value["message_reference"] = json!({
            "type": 1, "channel_id": from.to_string(), "message_id": of.to_string(),
        });
        let attachments = if self.world.spec.files && r.is_multiple_of(4) {
            parts::attachments(self.world, base, from, self.id, r)
        } else {
            json!([])
        };
        value["message_snapshots"] = json!([{ "message": {
            "type": 0, "content": format!("forwarded words about {}", text::word(r)),
            "embeds": [], "attachments": attachments, "timestamp": iso(ms_of(self.id) - 3_600_000),
            "edited_timestamp": null, "flags": 0, "mentions": [], "mention_roles": [], "components": [],
        } }]);
    }

    fn system(&self, value: &mut Value) {
        let kind = SYSTEM[(self.roll >> 40) as usize % SYSTEM.len()];
        value["type"] = json!(kind);
        value["content"] = json!(match kind {
            4 | 32 => "a new name",
            12 => "Another Server #news",
            _ => "",
        });
    }

    fn webhook(&self, value: &mut Value, r: u64) {
        let people = &self.world.people;
        let which = (r >> 8) % crate::people::WEBHOOKS;
        let name = HOOK_NAMES[(r >> 12) as usize % HOOK_NAMES.len()];
        value["author"] = people.webhook_author(which, name);
        value["webhook_id"] = json!(people.webhook_id(which).to_string());
        value["application_id"] = json!(people.webhook_id(which).to_string());
        if r.is_multiple_of(2) {
            value["embeds"] = parts::embeds(r >> 4);
        }
    }
}
