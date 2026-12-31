// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The fields of the native API's replies that a translation reads.
//!
//! Read back from JSON rather than shared as types, so the REST replies and the
//! live frames go through one translation. The contract test keeps them honest.

use serde::Deserialize;
use uuid::Uuid;

use crate::components::ComponentRow;

#[derive(Debug, Clone, Deserialize)]
pub(crate) struct Person {
    pub(crate) id: Uuid,
    pub(crate) username: String,
    pub(crate) account_display_name: String,
    pub(crate) nickname: Option<String>,
    pub(crate) created_at: i64,
    pub(crate) avatar_updated_at: Option<i64>,
    pub(crate) banner_updated_at: Option<i64>,
    #[serde(default)]
    pub(crate) role_ids: Vec<Uuid>,
    pub(crate) timed_out_until: Option<i64>,
    pub(crate) profile_color_rgb: Option<i64>,
    pub(crate) about: Option<String>,
    #[serde(default)]
    pub(crate) is_bot: bool,
    #[serde(default)]
    pub(crate) is_webhook: bool,
}

#[derive(Debug, Clone, Deserialize)]
pub(crate) struct Invite {
    pub(crate) code: String,
    pub(crate) max_uses: Option<i64>,
    pub(crate) uses: i64,
    pub(crate) expires_at: Option<i64>,
    pub(crate) created_at: i64,
    pub(crate) usable: bool,
    pub(crate) role_grant: Option<Uuid>,
    pub(crate) created_by: Option<Uuid>,
    pub(crate) channel_id: Option<Uuid>,
}

impl From<crate::store::Invite> for Invite {
    fn from(invite: crate::store::Invite) -> Self {
        Self {
            usable: invite.is_usable(crate::store::now_ms()),
            code: invite.code,
            max_uses: invite.max_uses,
            uses: invite.uses,
            expires_at: invite.expires_at,
            created_at: invite.created_at,
            role_grant: invite.role_grant.map(|id| id.0),
            created_by: invite.created_by.map(|id| id.0),
            channel_id: invite.channel_id.map(|id| id.0),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Default, Deserialize)]
pub(crate) struct Message {
    pub(crate) id: Uuid,
    pub(crate) channel_id: Uuid,
    pub(crate) author_id: Option<Uuid>,
    pub(crate) author_display_name: Option<String>,
    pub(crate) content: String,
    pub(crate) created_at: i64,
    pub(crate) edited_at: Option<i64>,
    pub(crate) reply_to_id: Option<Uuid>,
    pub(crate) thread_channel_id: Option<Uuid>,
    pub(crate) forwarded: Option<Forwarded>,
    #[serde(default)]
    pub(crate) reactions: Vec<Reaction>,
    pub(crate) poll: Option<Poll>,
    #[serde(default)]
    pub(crate) attachments: Vec<Attachment>,
    pub(crate) webhook_username: Option<String>,
    /// Whether it pinged the bot reading it, also through a reply.
    #[serde(default)]
    pub(crate) mentions_me: bool,
    #[serde(default)]
    pub(crate) components: Vec<ComponentRow>,
    #[serde(default)]
    pub(crate) link_previews_removed: bool,
}

#[derive(Debug, Clone, PartialEq, Deserialize)]
pub(crate) struct Forwarded {
    pub(crate) message_id: Uuid,
    pub(crate) channel_id: Uuid,
    pub(crate) created_at: i64,
    pub(crate) content: String,
}

#[derive(Debug, Clone, PartialEq, Deserialize)]
pub(crate) struct Reaction {
    pub(crate) emoji: String,
    pub(crate) count: i64,
    #[serde(default)]
    pub(crate) reacted: bool,
}

#[derive(Debug, Clone, PartialEq, Default, Deserialize)]
pub(crate) struct Attachment {
    /// The hex sha256 of its bytes.
    pub(crate) id: String,
    pub(crate) filename: String,
    pub(crate) content_type: String,
    pub(crate) size: i64,
    #[serde(default)]
    pub(crate) spoiler: bool,
    #[serde(default)]
    pub(crate) voice: bool,
    pub(crate) duration_ms: Option<i64>,
    pub(crate) waveform: Option<Vec<u8>>,
    pub(crate) width: Option<i64>,
    pub(crate) height: Option<i64>,
    /// Whether only one person and the bot may fetch it. No native answer says so.
    #[serde(skip)]
    pub(crate) private: bool,
}

#[derive(Debug, Clone, PartialEq, Deserialize)]
pub(crate) struct Poll {
    pub(crate) question: String,
    pub(crate) options: Vec<PollOption>,
    pub(crate) voted_option: Option<i64>,
    #[serde(default)]
    pub(crate) multiple: bool,
    pub(crate) voted_options: Option<Vec<i64>>,
    pub(crate) close_at: Option<i64>,
    #[serde(default)]
    pub(crate) closed: bool,
}

#[derive(Debug, Clone, PartialEq, Deserialize)]
pub(crate) struct PollOption {
    pub(crate) position: i64,
    pub(crate) label: String,
    pub(crate) votes: i64,
}

#[derive(Debug, Clone, Deserialize)]
pub(crate) struct Pin {
    #[serde(flatten)]
    pub(crate) message: Message,
    pub(crate) pinned_at: i64,
}

/// A private or group conversation.
#[derive(Debug, Clone, Deserialize)]
pub(crate) struct Dm {
    pub(crate) channel_id: Uuid,
}

#[derive(Debug, Clone, Deserialize)]
pub(crate) struct Reactor {
    pub(crate) user_id: Uuid,
}
