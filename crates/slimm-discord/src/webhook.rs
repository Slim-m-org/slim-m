// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A webhook, and what a post through one says beside the message itself.

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::ids::Snowflake;
use crate::message::MessageBody;
use crate::user::User;

/// One that posts into a channel; the other two types follow or answer.
pub const TYPE_INCOMING: i64 = 1;

pub const NAME_MAX: usize = 80;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Webhook {
    pub id: Snowflake,
    #[serde(rename = "type")]
    pub kind: i64,
    pub guild_id: Option<Snowflake>,
    pub channel_id: Option<Snowflake>,
    pub name: Option<String>,
    pub avatar: Option<String>,
    pub application_id: Option<Snowflake>,
    /// Who made it; left out for a request with the webhook's own token.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub user: Option<User>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub token: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
}

/// The body of a post through a webhook.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct PostBody {
    #[serde(flatten)]
    pub message: MessageBody,
    pub username: Option<String>,
    /// Always a string for libraries, but nothing here depends on it.
    pub avatar_url: Option<Value>,
    pub thread_name: Option<String>,
}
