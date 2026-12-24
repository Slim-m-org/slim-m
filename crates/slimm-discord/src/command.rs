// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Application commands: what a bot registers, and the rules for it.

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::embed::null_is_empty;
use crate::ids::Snowflake;

mod input;
mod loose;
mod read;
mod typed;
mod validate;

pub use input::{Refused, check, literal};
pub use loose::suggested;
pub use read::read;
pub use typed::{Typed, named, split};
pub use validate::validate;

/// The largest whole number an option takes, in either direction, as on Discord.
const WHOLE_MAX: u64 = (1 << 53) - 1;

pub const CHAT: u8 = 1;
pub const USER: u8 = 2;
pub const MESSAGE: u8 = 3;

/// Option types.
pub mod option {
    pub const SUBCOMMAND: u8 = 1;
    pub const SUBCOMMAND_GROUP: u8 = 2;
    pub const STRING: u8 = 3;
    pub const INTEGER: u8 = 4;
    pub const BOOLEAN: u8 = 5;
    pub const USER: u8 = 6;
    pub const CHANNEL: u8 = 7;
    pub const ROLE: u8 = 8;
    pub const MENTIONABLE: u8 = 9;
    pub const NUMBER: u8 = 10;
    pub const ATTACHMENT: u8 = 11;
}

/// The body of a create, an edit or one entry of a bulk overwrite; also what is stored.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct CommandBody {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub id: Option<Snowflake>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_text"
    )]
    pub name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub name_localizations: Option<Value>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_text"
    )]
    pub description: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub description_localizations: Option<Value>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::nested"
    )]
    pub options: Option<Vec<CommandOption>>,
    /// Absent leaves an edit alone; null means everybody.
    #[serde(skip_serializing_if = "Option::is_none", deserialize_with = "present")]
    pub default_member_permissions: Option<Value>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_flag"
    )]
    pub dm_permission: Option<bool>,
    /// The old name for "everybody may use it".
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_flag"
    )]
    pub default_permission: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub contexts: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub integration_types: Option<Value>,
    #[serde(
        rename = "type",
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_number"
    )]
    pub kind: Option<u8>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_flag"
    )]
    pub nsfw: Option<bool>,
}

/// Keeps a sent `null` as `Some(Null)`, apart from a field left out.
fn present<'de, D: serde::Deserializer<'de>>(from: D) -> Result<Option<Value>, D::Error> {
    Value::deserialize(from).map(Some)
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct CommandOption {
    #[serde(rename = "type")]
    pub kind: u8,
    pub name: String,
    pub description: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub name_localizations: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub description_localizations: Option<Value>,
    #[serde(
        skip_serializing_if = "std::ops::Not::not",
        deserialize_with = "crate::loose::flag"
    )]
    pub required: bool,
    #[serde(
        skip_serializing_if = "std::ops::Not::not",
        deserialize_with = "crate::loose::flag"
    )]
    pub autocomplete: bool,
    #[serde(
        skip_serializing_if = "Vec::is_empty",
        deserialize_with = "null_is_empty"
    )]
    pub choices: Vec<Choice>,
    #[serde(
        skip_serializing_if = "Vec::is_empty",
        deserialize_with = "null_is_empty"
    )]
    pub options: Vec<CommandOption>,
    #[serde(
        skip_serializing_if = "Vec::is_empty",
        deserialize_with = "null_is_empty"
    )]
    pub channel_types: Vec<u8>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub min_value: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub max_value: Option<Value>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_number"
    )]
    pub min_length: Option<i64>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_number"
    )]
    pub max_length: Option<i64>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Choice {
    pub name: String,
    pub value: Value,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub name_localizations: Option<Value>,
}

/// A registered command as Discord returns it.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Command {
    pub id: Snowflake,
    pub application_id: Snowflake,
    pub version: Snowflake,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub guild_id: Option<Snowflake>,
    pub default_member_permissions: Option<String>,
    #[serde(rename = "type")]
    pub kind: u8,
    pub name: String,
    pub name_localizations: Option<Value>,
    pub description: String,
    pub description_localizations: Option<Value>,
    pub dm_permission: bool,
    pub contexts: Option<Value>,
    pub integration_types: Vec<u8>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub options: Vec<CommandOption>,
    pub nsfw: bool,
}

impl CommandBody {
    /// Whom the command is for by default, as a permission set; `None` means everybody.
    pub fn member_permissions(&self) -> Option<u64> {
        let named = self.default_member_permissions.as_ref();
        match named.and_then(crate::permissions::parse) {
            None if self.default_permission == Some(false) => Some(0),
            other => other,
        }
    }
}

impl Command {
    pub fn is_group(&self) -> bool {
        self.options
            .iter()
            .any(|o| o.kind <= option::SUBCOMMAND_GROUP)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn null_permissions_differ_from_absent_ones() {
        let read = |v| serde_json::from_value::<CommandBody>(v).unwrap();
        assert_eq!(read(json!({})).default_member_permissions, None);
        let null = read(json!({"default_member_permissions": null}));
        assert_eq!(null.default_member_permissions, Some(Value::Null));
        assert_eq!(null.member_permissions(), None);
        assert_eq!(
            read(json!({"default_member_permissions": "8"})).member_permissions(),
            Some(8)
        );
        assert_eq!(
            read(json!({"default_permission": false})).member_permissions(),
            Some(0)
        );
    }
}
