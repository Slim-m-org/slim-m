// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Invites, and the little a stranger is shown of the server behind one.

use serde::{Deserialize, Serialize};

use crate::guild::Guild;
use crate::ids::Snowflake;
use crate::role::{Role, RoleColors};
use crate::user::User;

/// Longest life a bot may ask for, in seconds.
pub const MAX_AGE: i64 = 604_800;
pub const MAX_USES: i64 = 100;
pub const DEFAULT_AGE: i64 = 86_400;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct InviteGuild {
    pub id: Snowflake,
    pub name: String,
    pub splash: Option<String>,
    pub banner: Option<String>,
    pub description: Option<String>,
    pub icon: Option<String>,
    pub features: Vec<String>,
    pub verification_level: i64,
    pub vanity_url_code: Option<String>,
    pub nsfw_level: i64,
    pub nsfw: bool,
    pub premium_subscription_count: i64,
}

impl From<Guild> for InviteGuild {
    fn from(guild: Guild) -> Self {
        Self {
            id: guild.id,
            name: guild.name,
            splash: guild.splash,
            banner: guild.banner,
            description: guild.description,
            icon: guild.icon,
            features: guild.features,
            verification_level: guild.verification_level,
            vanity_url_code: guild.vanity_url_code,
            nsfw_level: guild.nsfw_level,
            nsfw: guild.nsfw,
            premium_subscription_count: guild.premium_subscription_count,
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct InviteChannel {
    pub id: Snowflake,
    #[serde(rename = "type")]
    pub kind: u8,
    pub name: Option<String>,
}

/// A role whoever comes in by the invite is given.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct InviteRole {
    pub id: Snowflake,
    pub name: String,
    pub position: i64,
    pub color: i64,
    pub colors: RoleColors,
    pub icon: Option<String>,
    pub unicode_emoji: Option<String>,
}

impl From<&Role> for InviteRole {
    fn from(role: &Role) -> Self {
        Self {
            id: role.id,
            name: role.name.clone(),
            position: role.position,
            color: role.color,
            colors: role.colors.clone(),
            icon: role.icon.clone(),
            unicode_emoji: role.unicode_emoji.clone(),
        }
    }
}

/// How often and how long an invite works; for those who manage it.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct InviteTerms {
    pub uses: i64,
    /// 0 for any number.
    pub max_uses: i64,
    /// In seconds; 0 for ever.
    pub max_age: i64,
    pub temporary: bool,
    pub created_at: String,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Invite {
    /// 0, an invite to a server.
    #[serde(rename = "type")]
    pub kind: u8,
    pub code: String,
    pub expires_at: Option<String>,
    pub guild: InviteGuild,
    pub guild_id: Snowflake,
    pub channel: Option<InviteChannel>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub inviter: Option<User>,
    #[serde(skip_serializing_if = "Vec::is_empty", default)]
    pub roles: Vec<InviteRole>,
    #[serde(flatten, skip_serializing_if = "Option::is_none")]
    pub terms: Option<InviteTerms>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub approximate_member_count: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub approximate_presence_count: Option<i64>,
}
