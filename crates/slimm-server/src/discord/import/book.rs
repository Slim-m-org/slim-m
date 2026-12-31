// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What Discord's ids are called here: people, roles, channels and emoji.

use std::collections::{HashMap, HashSet};

use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::text::{DiscordToken, NativeNames, scan_discord, to_native};
use slimm_discord::time::iso;
use slimm_discord_reader::Config as ReaderConfig;
use uuid::Uuid;

use crate::ids::UserId;
use crate::store::DELETED_PERSON;
use crate::store::discord_import::{CopiedEmojiRow, Origin, as_name};

#[derive(Debug, Clone)]
pub(super) struct KnownEmoji {
    pub id: Uuid,
    pub name: String,
}

#[derive(Debug, Default)]
pub(super) struct Book {
    pub key: [u8; 32],
    pub origin: Origin,
    /// Where Discord keeps files, the one they are fetched from first. None for a copy from Slack.
    pub stores: Vec<String>,
    pub accounts: HashMap<Snowflake, UserId>,
    /// How a person is called in text.
    pub people: HashMap<Snowflake, String>,
    /// People who have an account of their own here, by the name others mention them with.
    pub members: HashMap<Snowflake, String>,
    pub roles: HashMap<Snowflake, String>,
    pub channels: HashSet<Snowflake>,
    pub emoji: HashMap<Snowflake, KnownEmoji>,
    /// Those of other servers, which an earlier copy brought along.
    pub emoji_elsewhere: HashMap<Snowflake, CopiedEmojiRow>,
    /// Keyed hashes of people who asked to be left out.
    pub blocked: HashSet<Vec<u8>>,
}

pub(super) fn stores_of(origin: Origin, config: &ReaderConfig) -> Vec<String> {
    match origin {
        Origin::Discord => vec![config.cdn.clone(), config.media.clone()],
        Origin::Slack => Vec::new(),
    }
}

impl Book {
    pub fn is_blocked(&self, id: Snowflake) -> bool {
        !self.blocked.is_empty()
            && self
                .blocked
                .contains(&crate::store::discord_import::person_tag(&self.key, id))
    }

    /// Whether this is somebody who was removed: their number is zero where it was kept.
    fn is_gone(&self, id: Snowflake) -> bool {
        id.0 == 0 || self.is_blocked(id)
    }

    /// Discord's text in slim-m's words. Only a member's name pings-like; a person
    /// known from Discord alone is written so that it matches nobody here.
    pub fn text(&self, text: &str, mentioned: &HashMap<Snowflake, String>) -> String {
        let mut out = String::with_capacity(text.len());
        let mut copied = 0;
        for (range, token) in scan_discord(text) {
            let Some(written) = self.token(&token, &text[range.clone()], mentioned) else {
                continue;
            };
            out.push_str(&text[copied..range.start]);
            out.push_str(&written);
            copied = range.end;
        }
        out.push_str(&text[copied..]);
        out
    }

    /// [`Self::text`] for a line that is shown as it stands, such as a topic: names and no ids.
    pub fn plain(&self, text: &str, channels: &HashMap<Snowflake, String>) -> String {
        let mut out = String::with_capacity(text.len());
        let mut copied = 0;
        for (range, token) in scan_discord(text) {
            out.push_str(&text[copied..range.start]);
            out.push_str(&self.name_of(&token, channels));
            copied = range.end;
        }
        out.push_str(&text[copied..]);
        out
    }

    /// One that is not here is written so that this Space's own of the same name is not taken for
    /// it. Slack's emoji are names and nothing else.
    fn emoji(&self, name: &str, id: Snowflake) -> String {
        if let Some(known) = self.emoji.get(&id) {
            return format!(":{}:", known.name);
        }
        match self.emoji_elsewhere.get(&id) {
            Some(known) => known.written(name),
            None if self.origin == Origin::Slack => format!(":{name}:"),
            None => as_name(name),
        }
    }

    fn name_of(&self, token: &DiscordToken<'_>, channels: &HashMap<Snowflake, String>) -> String {
        let or = |name: Option<&String>, else_: &str| name.map_or(else_, |n| n.as_str()).to_owned();
        match token {
            DiscordToken::User(id) if self.is_gone(*id) => format!("@{DELETED_PERSON}"),
            DiscordToken::User(id) => format!("@{}", or(self.people.get(id), "somebody")),
            DiscordToken::Role(id) => format!("@{}", or(self.roles.get(id), "unknown role")),
            DiscordToken::Channel(id) => format!("#{}", or(channels.get(id), "unknown channel")),
            DiscordToken::Emoji { name, .. } => format!(":{name}:"),
            // Nobody's own clock is known here.
            DiscordToken::Time { unix, .. } => {
                let time = iso(unix.saturating_mul(1000));
                format!("{} {} UTC", &time[..10], &time[11..16])
            }
            DiscordToken::Command(name) => format!("/{name}"),
        }
    }

    fn token(
        &self,
        token: &DiscordToken<'_>,
        as_sent: &str,
        mentioned: &HashMap<Snowflake, String>,
    ) -> Option<String> {
        match token {
            DiscordToken::User(id) => {
                if let Some(member) = self.members.get(id) {
                    return Some(format!("@{member}"));
                }
                if self.is_gone(*id) {
                    return Some(format!("\\@{DELETED_PERSON}"));
                }
                let name = self.people.get(id).or_else(|| mentioned.get(id))?;
                Some(format!("\\@{name}"))
            }
            DiscordToken::Role(id) => {
                let name = self.roles.get(id)?;
                Some(match name.contains([']', '\n']) {
                    true => format!("\\@{name}"),
                    false => format!("@[{name}]"),
                })
            }
            DiscordToken::Channel(id) => self
                .channels
                .contains(id)
                .then(|| format!("<#{}>", id.imported_uuid(Kind::Channel, &self.key))),
            DiscordToken::Emoji { name, id } => Some(self.emoji(name, *id)),
            DiscordToken::Time { .. } | DiscordToken::Command(_) => {
                Some(to_native(as_sent, &NativeNames::default(), None))
            }
        }
    }
}
