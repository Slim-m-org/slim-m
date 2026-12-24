// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A person or a bot, without anything a server adds.

use serde::{Deserialize, Serialize};

use crate::ids::Snowflake;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct User {
    pub id: Snowflake,
    pub username: String,
    /// Always "0" for an account of ours: names are unique without a number.
    pub discriminator: String,
    pub global_name: Option<String>,
    pub avatar: Option<String>,
    pub bot: bool,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub system: bool,
    pub banner: Option<String>,
    pub accent_color: Option<i64>,
    pub avatar_decoration_data: Option<serde_json::Value>,
    pub collectibles: Option<serde_json::Value>,
    pub primary_guild: Option<serde_json::Value>,
    pub public_flags: i64,
    pub flags: i64,
}

impl User {
    pub fn new(id: Snowflake, username: String) -> Self {
        Self {
            id,
            username,
            discriminator: "0".to_owned(),
            ..Self::default()
        }
    }

    /// What Discord shows: the display name, or the username without one.
    pub fn shown_name(&self) -> &str {
        self.global_name.as_deref().unwrap_or(&self.username)
    }
}

/// The bot's own account, which carries a few fields nobody else sees.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct OwnUser {
    #[serde(flatten)]
    pub user: User,
    pub mfa_enabled: bool,
    pub locale: String,
    pub premium_type: i64,
    pub email: Option<String>,
    pub verified: bool,
}

impl From<User> for OwnUser {
    fn from(user: User) -> Self {
        Self {
            user,
            locale: "en-US".to_owned(),
            verified: true,
            ..Self::default()
        }
    }
}
