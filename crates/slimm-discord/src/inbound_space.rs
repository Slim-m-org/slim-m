// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's server, channels, roles and members as an importer reads them.

use serde_json::{Map, Value};

use crate::ids::Snowflake;
use crate::inbound::{Person, id, leftovers, list, text};
use crate::permissions;
use crate::time;

/// What becomes of a kind of channel.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Place {
    Category,
    Text,
    Voice,
    /// Every post is a message with a thread.
    Forum,
    Thread,
    /// Nothing to hold: a directory of other servers, or a kind not known yet.
    None,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Rule {
    /// A role, or one person.
    pub is_role: bool,
    pub target: Snowflake,
    pub allow: u64,
    pub deny: u64,
}

/// A list of rules as Discord sends it with a channel.
pub fn rules_of(value: &Value) -> Vec<Rule> {
    list(value).iter().filter_map(read_rule).collect()
}

#[derive(Debug, Clone)]
pub struct Channel {
    pub id: Snowflake,
    pub kind: i64,
    pub place: Place,
    pub name: String,
    pub topic: Option<String>,
    pub position: i64,
    pub parent: Option<Snowflake>,
    pub slow_mode: i64,
    pub user_limit: i64,
    pub age_restricted: bool,
    pub rules: Vec<Rule>,
    pub last_message: Option<Snowflake>,
    /// Threads only: who started it, how much was said, and whether it is private.
    pub owner: Option<Snowflake>,
    pub said: u64,
    pub is_private: bool,
    pub is_archived: bool,
    pub archived_at: Option<String>,
    pub is_locked: bool,
    /// Whether everybody in a private one may bring in others.
    pub is_invitable: bool,
    pub tags: Vec<Snowflake>,
    /// A forum's tags by id.
    pub offered_tags: Vec<(Snowflake, String)>,
}

impl Channel {
    pub fn read(value: &Value) -> Option<Self> {
        let kind = value["type"].as_i64()?;
        let about = &value["thread_metadata"];
        Some(Self {
            id: id(&value["id"])?,
            kind,
            place: match kind {
                0 | 5 => Place::Text,
                2 | 13 => Place::Voice,
                4 => Place::Category,
                10..=12 => Place::Thread,
                15 | 16 => Place::Forum,
                _ => Place::None,
            },
            name: text(&value["name"]).unwrap_or_else(|| "unnamed".to_owned()),
            topic: text(&value["topic"]),
            position: value["position"].as_i64().unwrap_or(0),
            parent: id(&value["parent_id"]),
            slow_mode: value["rate_limit_per_user"].as_i64().unwrap_or(0),
            user_limit: value["user_limit"].as_i64().unwrap_or(0),
            age_restricted: value["nsfw"].as_bool().unwrap_or(false),
            rules: rules_of(&value["permission_overwrites"]),
            last_message: id(&value["last_message_id"]),
            owner: id(&value["owner_id"]),
            said: value["total_message_sent"]
                .as_u64()
                .or_else(|| value["message_count"].as_u64())
                .unwrap_or(0),
            is_private: kind == 12,
            is_archived: about["archived"].as_bool().unwrap_or(false),
            archived_at: text(&about["archive_timestamp"]),
            is_locked: about["locked"].as_bool().unwrap_or(false),
            is_invitable: about["invitable"].as_bool().unwrap_or(true),
            tags: list(&value["applied_tags"]).iter().filter_map(id).collect(),
            offered_tags: list(&value["available_tags"])
                .iter()
                .filter_map(|t| Some((id(&t["id"])?, text(&t["name"])?)))
                .collect(),
        })
    }
}

fn read_rule(value: &Value) -> Option<Rule> {
    Some(Rule {
        // Old servers wrote a word here, newer ones a number.
        is_role: value["type"] == 0 || value["type"] == "role" || value["type"] == "0",
        target: id(&value["id"])?,
        allow: permissions::parse(&value["allow"]).unwrap_or(0),
        deny: permissions::parse(&value["deny"]).unwrap_or(0),
    })
}

#[derive(Debug, Clone)]
pub struct Role {
    pub id: Snowflake,
    pub name: String,
    pub color: Option<u32>,
    pub hoist: bool,
    pub position: i64,
    pub permissions: u64,
    /// Belongs to a bot, boosters or a subscription, so nobody can hand it out.
    pub managed: bool,
    pub mentionable: bool,
}

impl Role {
    pub fn read(value: &Value) -> Option<Self> {
        let color = value["colors"]["primary_color"]
            .as_u64()
            .or_else(|| value["color"].as_u64());
        Some(Self {
            id: id(&value["id"])?,
            name: text(&value["name"]).unwrap_or_else(|| "role".to_owned()),
            color: color
                .filter(|c| *c != 0)
                .and_then(|c| u32::try_from(c).ok()),
            hoist: value["hoist"].as_bool().unwrap_or(false),
            position: value["position"].as_i64().unwrap_or(0),
            permissions: permissions::parse(&value["permissions"]).unwrap_or(0),
            managed: value["managed"].as_bool().unwrap_or(false),
            mentionable: value["mentionable"].as_bool().unwrap_or(false),
        })
    }
}

#[derive(Debug, Clone)]
pub struct Member {
    pub person: Person,
    pub nick: Option<String>,
    pub roles: Vec<Snowflake>,
    pub joined_ms: Option<i64>,
    pub keep: Map<String, Value>,
}

impl Member {
    pub fn read(value: &Value) -> Option<Self> {
        Some(Self {
            person: Person::read(&value["user"])?,
            nick: text(&value["nick"]),
            roles: list(&value["roles"]).iter().filter_map(id).collect(),
            joined_ms: value["joined_at"].as_str().and_then(time::parse),
            keep: leftovers(value, &["user", "nick", "roles", "joined_at"]),
        })
    }
}

#[derive(Debug, Clone)]
pub struct Emoji {
    pub id: Snowflake,
    pub name: String,
    pub animated: bool,
}

impl Emoji {
    pub fn read(value: &Value) -> Option<Self> {
        Some(Self {
            id: id(&value["id"])?,
            name: text(&value["name"])?,
            animated: value["animated"].as_bool().unwrap_or(false),
        })
    }
}

#[derive(Debug, Clone)]
pub struct Guild {
    pub id: Snowflake,
    pub name: String,
    pub icon: Option<String>,
    pub description: Option<String>,
    pub banner: Option<String>,
    pub rules_channel: Option<Snowflake>,
    pub afk_channel: Option<Snowflake>,
    pub afk_seconds: i64,
    /// What the server set for whoever chose nothing: a notification for mentions alone.
    pub only_mentions: bool,
    pub roles: Vec<Role>,
    pub emoji: Vec<Emoji>,
}

impl Guild {
    pub fn read(value: &Value) -> Option<Self> {
        Some(Self {
            id: id(&value["id"])?,
            name: text(&value["name"]).unwrap_or_default(),
            icon: text(&value["icon"]),
            description: text(&value["description"]),
            banner: text(&value["banner"]),
            rules_channel: id(&value["rules_channel_id"]),
            afk_channel: id(&value["afk_channel_id"]),
            afk_seconds: value["afk_timeout"].as_i64().unwrap_or(0),
            only_mentions: value["default_message_notifications"].as_i64() == Some(1),
            roles: list(&value["roles"])
                .iter()
                .filter_map(Role::read)
                .collect(),
            emoji: list(&value["emojis"])
                .iter()
                .filter_map(Emoji::read)
                .collect(),
        })
    }
}

/// The names of what a set of Discord rights holds that slim-m has no word for.
pub fn rights_without_a_place(bits: u64) -> Vec<&'static str> {
    const NAMES: [(u32, &str); 30] = [
        (8, "priority speaker"),
        (9, "video and screen share"),
        (12, "text to speech"),
        (14, "embed links"),
        (16, "read message history"),
        (18, "use external emoji"),
        (19, "view server insights"),
        (22, "mute members"),
        (23, "deafen members"),
        (25, "use voice activity"),
        (27, "manage nicknames"),
        (29, "manage webhooks"),
        (30, "manage expressions"),
        (31, "use application commands"),
        (32, "request to speak"),
        (33, "manage events"),
        (34, "manage threads"),
        (35, "create public threads"),
        (36, "create private threads"),
        (37, "use external stickers"),
        (38, "send in threads"),
        (39, "use activities"),
        (40, "time out members"),
        (43, "create expressions"),
        (44, "create events"),
        (45, "use external sounds"),
        (46, "send voice messages"),
        (49, "send polls"),
        (51, "pin messages"),
        (52, "bypass slow mode"),
    ];
    let held = NAMES.iter().filter(|(bit, _)| bits >> bit & 1 == 1);
    held.map(|(_, name)| *name).collect()
}
