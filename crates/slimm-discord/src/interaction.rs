// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a person's click, command or form becomes, and what the bot answers with.

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::command::Choice;
use crate::component::Component;
use crate::ids::Snowflake;
use crate::member::Member;
use crate::message::{FLAG_EPHEMERAL, Message};
use crate::user::User;

pub const PING: u8 = 1;
pub const COMMAND: u8 = 2;
pub const COMPONENT: u8 = 3;
pub const AUTOCOMPLETE: u8 = 4;
pub const MODAL_SUBMIT: u8 = 5;

/// Callback types, the `type` of the bot's first answer.
pub mod reply {
    pub const PONG: u8 = 1;
    pub const MESSAGE: u8 = 4;
    pub const DEFERRED_MESSAGE: u8 = 5;
    pub const DEFERRED_UPDATE: u8 = 6;
    pub const UPDATE: u8 = 7;
    pub const AUTOCOMPLETE: u8 = 8;
    pub const MODAL: u8 = 9;
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Interaction {
    pub id: Snowflake,
    pub application_id: Snowflake,
    #[serde(rename = "type")]
    pub kind: u8,
    pub token: String,
    pub version: u8,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub data: Option<InteractionData>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub guild_id: Option<Snowflake>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub guild: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub channel_id: Option<Snowflake>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub channel: Option<Value>,
    /// In a server; its `user` is set.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub member: Option<Member>,
    /// In a private message.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub user: Option<User>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub message: Option<Box<Message>>,
    pub app_permissions: String,
    pub locale: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub guild_locale: Option<String>,
    pub entitlements: Vec<Value>,
    pub authorizing_integration_owners: Map<String, Value>,
    pub context: u8,
    pub attachment_size_limit: u64,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct InteractionData {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub id: Option<Snowflake>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    #[serde(rename = "type", skip_serializing_if = "Option::is_none")]
    pub kind: Option<u8>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub options: Vec<OptionValue>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub resolved: Option<Resolved>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub guild_id: Option<Snowflake>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub target_id: Option<Snowflake>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub custom_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub component_type: Option<u8>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub values: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub components: Vec<Component>,
}

/// One filled-in option; a subcommand holds its own in `options`.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct OptionValue {
    pub name: String,
    #[serde(rename = "type")]
    pub kind: u8,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub value: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub options: Option<Vec<OptionValue>>,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub focused: bool,
}

/// The objects behind the ids in `options` or `values`, keyed by id.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Resolved {
    #[serde(skip_serializing_if = "Map::is_empty")]
    pub users: Map<String, Value>,
    #[serde(skip_serializing_if = "Map::is_empty")]
    pub members: Map<String, Value>,
    #[serde(skip_serializing_if = "Map::is_empty")]
    pub roles: Map<String, Value>,
    #[serde(skip_serializing_if = "Map::is_empty")]
    pub channels: Map<String, Value>,
    #[serde(skip_serializing_if = "Map::is_empty")]
    pub messages: Map<String, Value>,
    #[serde(skip_serializing_if = "Map::is_empty")]
    pub attachments: Map<String, Value>,
}

impl Resolved {
    pub fn is_empty(&self) -> bool {
        self == &Self::default()
    }
}

/// The bot's first answer; what `data` holds depends on the type.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct Callback {
    #[serde(rename = "type")]
    pub kind: u8,
    pub data: Option<Value>,
}

/// What `data` says of any answer with a message, also of one that is still to come.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct ReplyFlags {
    #[serde(deserialize_with = "crate::loose::maybe_number")]
    flags: Option<i64>,
}

impl ReplyFlags {
    /// Whether only the person who asked is to see it.
    pub fn is_private(&self) -> bool {
        self.flags.unwrap_or(0) & FLAG_EPHEMERAL != 0
    }
}

#[derive(Debug, Clone, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Modal {
    pub custom_id: String,
    pub title: String,
    #[serde(deserialize_with = "crate::loose::nested")]
    pub components: Vec<Component>,
}

#[derive(Debug, Clone, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Suggestions {
    #[serde(deserialize_with = "crate::loose::nested")]
    pub choices: Vec<Choice>,
}
