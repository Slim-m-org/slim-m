// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A server, and the larger form the gateway sends on connect.

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::channel::Channel;
use crate::emoji::Emoji;
use crate::ids::Snowflake;
use crate::member::Member;
use crate::role::Role;

/// The one place calls are carried: where this server is.
pub const REGION: &str = "this-server";
/// Of the system channel's flags: nobody is welcomed there. The others are about things that do
/// not exist here, so those are always suppressed.
pub const SUPPRESS_JOINS: i64 = 1;
pub const SUPPRESS_THE_REST: i64 = 0b11_1110;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Guild {
    pub id: Snowflake,
    pub name: String,
    pub icon: Option<String>,
    pub description: Option<String>,
    pub home_header: Option<String>,
    pub splash: Option<String>,
    pub discovery_splash: Option<String>,
    pub features: Vec<String>,
    pub banner: Option<String>,
    pub owner_id: Snowflake,
    pub application_id: Option<Snowflake>,
    pub region: String,
    pub afk_channel_id: Option<Snowflake>,
    pub afk_timeout: i64,
    pub system_channel_id: Option<Snowflake>,
    pub system_channel_flags: i64,
    pub widget_enabled: bool,
    pub widget_channel_id: Option<Snowflake>,
    pub verification_level: i64,
    pub roles: Vec<Role>,
    pub default_message_notifications: i64,
    pub mfa_level: i64,
    pub explicit_content_filter: i64,
    pub max_presences: Option<i64>,
    pub max_members: i64,
    pub max_stage_video_channel_users: i64,
    pub max_video_channel_users: i64,
    pub vanity_url_code: Option<String>,
    pub premium_tier: i64,
    pub premium_subscription_count: i64,
    pub preferred_locale: String,
    pub rules_channel_id: Option<Snowflake>,
    pub safety_alerts_channel_id: Option<Snowflake>,
    pub public_updates_channel_id: Option<Snowflake>,
    pub premium_progress_bar_enabled: bool,
    pub nsfw: bool,
    pub nsfw_level: i64,
    pub emojis: Vec<Emoji>,
    pub stickers: Vec<Value>,
    pub incidents_data: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub approximate_member_count: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub approximate_presence_count: Option<i64>,
}

impl Guild {
    /// A server with the values Discord gives one nobody has configured.
    pub fn new(id: Snowflake, name: String, owner_id: Snowflake) -> Self {
        Self {
            id,
            name,
            owner_id,
            region: REGION.to_owned(),
            afk_timeout: 300,
            max_members: 500_000,
            max_stage_video_channel_users: 50,
            max_video_channel_users: 25,
            preferred_locale: "en-US".to_owned(),
            ..Self::default()
        }
    }
}

/// What somebody is shown of a server before they are in it.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct GuildPreview {
    pub id: Snowflake,
    pub name: String,
    pub icon: Option<String>,
    pub description: Option<String>,
    pub home_header: Option<String>,
    pub splash: Option<String>,
    pub discovery_splash: Option<String>,
    pub features: Vec<String>,
    pub approximate_member_count: i64,
    pub approximate_presence_count: i64,
    pub emojis: Vec<Emoji>,
    pub stickers: Vec<Value>,
}

impl From<Guild> for GuildPreview {
    fn from(guild: Guild) -> Self {
        Self {
            id: guild.id,
            name: guild.name,
            icon: guild.icon,
            description: guild.description,
            home_header: guild.home_header,
            splash: guild.splash,
            discovery_splash: guild.discovery_splash,
            features: guild.features,
            approximate_member_count: guild.approximate_member_count.unwrap_or_default(),
            approximate_presence_count: guild.approximate_presence_count.unwrap_or_default(),
            emojis: guild.emojis,
            stickers: guild.stickers,
        }
    }
}

/// `GUILD_CREATE`: the server and everything in it that the bot may see.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct GuildCreate {
    #[serde(flatten)]
    pub guild: Guild,
    pub joined_at: String,
    pub large: bool,
    pub unavailable: bool,
    pub member_count: i64,
    pub members: Vec<Member>,
    pub channels: Vec<Channel>,
    pub threads: Vec<Channel>,
    pub presences: Vec<Value>,
    pub voice_states: Vec<Value>,
    pub stage_instances: Vec<Value>,
    pub guild_scheduled_events: Vec<Value>,
    pub soundboard_sounds: Vec<Value>,
}
