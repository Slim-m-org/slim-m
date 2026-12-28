// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A message as bots read it, and the body they send.

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::attachment::{Attachment, AttachmentRequest};
use crate::channel::Channel;
use crate::component::Component;
use crate::embed::{Embed, null_is_empty};
use crate::emoji::Reaction;
use crate::ids::Snowflake;
use crate::text::AllowedMentions;
use crate::user::User;

pub const TYPE_DEFAULT: i64 = 0;
pub const TYPE_REPLY: i64 = 19;
pub const TYPE_CHAT_INPUT_COMMAND: i64 = 20;
pub const TYPE_CONTEXT_MENU_COMMAND: i64 = 23;

pub const FLAG_SUPPRESS_EMBEDS: i64 = 1 << 2;
pub const FLAG_HAS_THREAD: i64 = 1 << 5;
pub const FLAG_EPHEMERAL: i64 = 1 << 6;
pub const FLAG_LOADING: i64 = 1 << 7;
pub const FLAG_SUPPRESS_NOTIFICATIONS: i64 = 1 << 12;
pub const FLAG_VOICE_MESSAGE: i64 = 1 << 13;
pub const FLAG_COMPONENTS_V2: i64 = 1 << 15;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Message {
    pub id: Snowflake,
    pub channel_id: Snowflake,
    pub author: User,
    pub content: String,
    pub timestamp: String,
    pub edited_timestamp: Option<String>,
    pub tts: bool,
    pub mention_everyone: bool,
    pub mentions: Vec<User>,
    pub mention_roles: Vec<Snowflake>,
    pub attachments: Vec<Attachment>,
    pub embeds: Vec<Embed>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub reactions: Vec<Reaction>,
    pub pinned: bool,
    #[serde(rename = "type")]
    pub kind: i64,
    pub flags: i64,
    pub components: Vec<Component>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub webhook_id: Option<Snowflake>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub application_id: Option<Snowflake>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub message_reference: Option<Reference>,
    /// Outer `None`: left out. Inner `None`: null, the replied message is gone.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub referenced_message: Option<Option<Box<Message>>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub message_snapshots: Option<Vec<Value>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub interaction_metadata: Option<Value>,
    /// The older form of the same, which discord.py 2.3 and many bots still read.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub interaction: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub thread: Option<Channel>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub poll: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub nonce: Option<Value>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Reference {
    #[serde(rename = "type")]
    pub kind: i64,
    pub channel_id: Snowflake,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub message_id: Option<Snowflake>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub guild_id: Option<Snowflake>,
}

/// The body of a send, an edit, a followup or an interaction reply. An edit
/// must tell an absent field from an empty one, so those stay optional.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct MessageBody {
    #[serde(deserialize_with = "crate::loose::maybe_text")]
    pub content: Option<String>,
    #[serde(deserialize_with = "crate::loose::maybe_flag")]
    pub tts: Option<bool>,
    pub nonce: Option<Value>,
    #[serde(deserialize_with = "crate::loose::maybe_flag")]
    pub enforce_nonce: Option<bool>,
    #[serde(deserialize_with = "crate::loose::nested")]
    pub embeds: Option<Vec<Embed>>,
    /// The single embed that API v9 still took.
    #[serde(deserialize_with = "crate::loose::nested")]
    pub embed: Option<Embed>,
    #[serde(deserialize_with = "crate::loose::nested")]
    pub components: Option<Vec<Component>>,
    #[serde(deserialize_with = "crate::loose::nested")]
    pub attachments: Option<Vec<AttachmentRequest>>,
    #[serde(deserialize_with = "crate::loose::nested")]
    pub allowed_mentions: Option<AllowedMentions>,
    pub message_reference: Option<ReferenceBody>,
    #[serde(deserialize_with = "crate::loose::maybe_number")]
    pub flags: Option<i64>,
    #[serde(deserialize_with = "null_is_empty")]
    pub sticker_ids: Vec<Snowflake>,
    pub poll: Option<Value>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct ReferenceBody {
    #[serde(rename = "type")]
    pub kind: Option<i64>,
    pub message_id: Option<Snowflake>,
    pub channel_id: Option<Snowflake>,
    pub guild_id: Option<Snowflake>,
    #[serde(deserialize_with = "crate::loose::maybe_flag")]
    pub fail_if_not_exists: Option<bool>,
}

impl MessageBody {
    /// The embeds of either spelling.
    pub fn take_embeds(&mut self) -> Option<Vec<Embed>> {
        let single = self.embed.take().map(|embed| vec![embed]);
        self.embeds.take().or(single)
    }

    pub fn has_flag(&self, flag: i64) -> bool {
        self.flags.unwrap_or(0) & flag != 0
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn an_edit_tells_absent_from_empty() {
        let absent: MessageBody = serde_json::from_value(json!({"content": "x"})).unwrap();
        assert!(absent.embeds.is_none());
        let emptied: MessageBody = serde_json::from_value(json!({"embeds": []})).unwrap();
        assert_eq!(emptied.embeds, Some(vec![]));
    }

    #[test]
    fn a_missing_reply_target_is_null_and_no_reply_is_absent() {
        let mut message = Message::default();
        assert!(
            serde_json::to_value(&message)
                .unwrap()
                .get("referenced_message")
                .is_none()
        );
        message.referenced_message = Some(None);
        let sent = serde_json::to_value(&message).unwrap();
        assert!(sent.get("referenced_message").is_some_and(Value::is_null));
    }

    #[test]
    fn the_old_single_embed_still_counts() {
        let mut body: MessageBody =
            serde_json::from_value(json!({"embed": {"title": "t"}})).unwrap();
        assert_eq!(body.take_embeds().unwrap()[0].title.as_deref(), Some("t"));
    }
}
