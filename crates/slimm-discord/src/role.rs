// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A role of a server.

use serde::{Deserialize, Serialize};

use crate::ids::Snowflake;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Role {
    pub id: Snowflake,
    pub name: String,
    /// The old single colour, still what most bots read.
    pub color: i64,
    pub colors: RoleColors,
    pub hoist: bool,
    pub icon: Option<String>,
    pub unicode_emoji: Option<String>,
    pub position: i64,
    pub permissions: String,
    pub managed: bool,
    pub mentionable: bool,
    pub flags: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tags: Option<RoleTags>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct RoleColors {
    pub primary_color: i64,
    pub secondary_color: Option<i64>,
    pub tertiary_color: Option<i64>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct RoleTags {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub bot_id: Option<Snowflake>,
}
