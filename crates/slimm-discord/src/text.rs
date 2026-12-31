// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Message text both ways: mentions and custom emoji. A time stays as it is.
//!
//! slim-m writes a person as `@username`, a role as `@[Name]`, a channel as
//! `<#uuid>` and a custom emoji as `:name:`. Discord writes ids. Both scans
//! leave code alone, and both only find what is there: the caller looks the
//! names up and passes them back in.

use std::collections::HashMap;

use serde::{Deserialize, Serialize};

use crate::ids::Snowflake;

mod discord;
mod files;
mod native;
mod shortcodes;
mod time;

pub use discord::{DiscordToken, scan_discord, to_native};
pub use files::{FileLink, file_links, file_path, without_file_link};
pub use native::{NativeToken, scan_native, to_discord};
pub use shortcodes::{standard_emoji, with_standard_emoji};
pub use time::with_written_times;

/// What Discord's ids are called here. A missing entry leaves the text as sent.
#[derive(Debug, Clone, Default)]
pub struct NativeNames {
    pub users: HashMap<Snowflake, String>,
    pub roles: HashMap<Snowflake, String>,
    /// The channel's UUID, as slim-m writes it between `<#` and `>`.
    pub channels: HashMap<Snowflake, String>,
    /// Those the writer may use, as text here holds them.
    pub emoji: HashMap<Snowflake, String>,
}

/// What our names are called on Discord. Names are looked up in lower case.
#[derive(Debug, Clone, Default)]
pub struct DiscordNames {
    pub users: HashMap<String, Snowflake>,
    pub roles: HashMap<String, Snowflake>,
    pub channels: HashMap<String, Snowflake>,
    pub emoji: HashMap<String, NamedEmoji>,
}

/// A custom emoji, with the name Discord's side knows it by.
#[derive(Debug, Clone)]
pub struct NamedEmoji {
    pub id: Snowflake,
    pub name: String,
    pub animated: bool,
}

/// Whom a bot's message may ping. Absent fields allow everything, as on Discord.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct AllowedMentions {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub parse: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub users: Option<Vec<Snowflake>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub roles: Option<Vec<Snowflake>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub replied_user: Option<bool>,
}

impl AllowedMentions {
    fn parses(&self, what: &str) -> bool {
        match &self.parse {
            Some(list) => list.iter().any(|entry| entry == what),
            None => false,
        }
    }

    pub fn everyone(&self) -> bool {
        self.parses("everyone")
    }

    pub fn user(&self, id: Snowflake) -> bool {
        self.parses("users") || self.users.as_ref().is_some_and(|ids| ids.contains(&id))
    }

    /// Whether nobody at all may be mentioned, the author of a replied-to message included.
    pub fn nobody(&self) -> bool {
        let none = |ids: &Option<Vec<Snowflake>>| ids.as_ref().is_none_or(Vec::is_empty);
        self.parse.as_ref().is_none_or(Vec::is_empty)
            && none(&self.users)
            && none(&self.roles)
            && self.replied_user != Some(true)
    }

    /// Whether plain `@name` text may still reach a person.
    pub fn any_user(&self) -> bool {
        self.parses("users")
    }

    pub fn role(&self, id: Snowflake) -> bool {
        self.parses("roles") || self.roles.as_ref().is_some_and(|ids| ids.contains(&id))
    }
}

/// The end of the code span or fenced block opening at `at`, or `None` when none does.
fn code_end(text: &str, at: usize) -> Option<usize> {
    let rest = &text[at..];
    if let Some(body) = rest.strip_prefix("```") {
        return Some(body.find("```").map_or(text.len(), |end| at + end + 6));
    }
    let body = rest.strip_prefix('`')?;
    let end = body.find(['`', '\n'])?;
    (body.as_bytes()[end] == b'`').then_some(at + end + 2)
}

/// Whether an odd run of backslashes stands before `at`.
fn escaped(text: &str, at: usize) -> bool {
    let run = text.as_bytes()[..at]
        .iter()
        .rev()
        .take_while(|b| **b == b'\\');
    run.count() % 2 == 1
}
