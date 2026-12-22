// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A person in a server: roles, nickname and time-out.

use serde::{Deserialize, Serialize};

use crate::ids::Snowflake;
use crate::user::User;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Member {
    /// Left out where the event carries the user beside the member.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub user: Option<User>,
    pub nick: Option<String>,
    pub avatar: Option<String>,
    pub banner: Option<String>,
    /// Never holds the everyone role.
    pub roles: Vec<Snowflake>,
    pub joined_at: String,
    pub premium_since: Option<String>,
    pub deaf: bool,
    pub mute: bool,
    pub flags: i64,
    pub pending: bool,
    pub communication_disabled_until: Option<String>,
    /// Only on an interaction: the rights in its channel.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub permissions: Option<String>,
}

impl Member {
    /// The form message and typing events carry, next to a user object.
    pub fn without_user(mut self) -> Self {
        self.user = None;
        self
    }
}
