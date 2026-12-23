// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What Discord's ids are called here: people, roles, channels and emoji.

use std::collections::{HashMap, HashSet};

use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::text::{DiscordToken, NativeNames, scan_discord, to_native};
use uuid::Uuid;

use crate::ids::UserId;

#[derive(Debug, Clone)]
pub(super) struct KnownEmoji {
    pub id: Uuid,
    pub name: String,
}

#[derive(Debug, Default)]
pub(super) struct Book {
    pub key: [u8; 32],
    pub accounts: HashMap<Snowflake, UserId>,
    /// How a person is called in text.
    pub people: HashMap<Snowflake, String>,
    /// People who have an account of their own here, by the name others mention them with.
    pub members: HashMap<Snowflake, String>,
    pub roles: HashMap<Snowflake, String>,
    pub channels: HashSet<Snowflake>,
    pub emoji: HashMap<Snowflake, KnownEmoji>,
    /// Keyed hashes of people who asked to be left out.
    pub blocked: HashSet<Vec<u8>>,
}

impl Book {
    pub fn is_blocked(&self, id: Snowflake) -> bool {
        !self.blocked.is_empty()
            && self
                .blocked
                .contains(&crate::store::discord_import::person_tag(&self.key, id))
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
                if self.is_blocked(*id) {
                    return Some("\\@somebody".to_owned());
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
            DiscordToken::Emoji { name, id } => {
                let name = self
                    .emoji
                    .get(id)
                    .map_or(*name, |known| known.name.as_str());
                Some(format!(":{name}:"))
            }
            DiscordToken::Time { .. } | DiscordToken::Command(_) => {
                Some(to_native(as_sent, &NativeNames::default(), None))
            }
        }
    }
}
