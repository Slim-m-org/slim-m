// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The AFK timeout: how long a member may sit in a call without speaking, and what the server
//! does about it. Enforced by the AFK sweep; clients only read the setting through the admin route.

use anyhow::Context;

use super::{Store, now_ms};
use crate::ids::ChannelId;

/// The longest timeout an admin may set, in minutes.
pub const MAX_AFK_TIMEOUT_MINUTES: i64 = 240;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum AfkAction {
    #[default]
    Disconnect,
    Move,
}

impl AfkAction {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Disconnect => "disconnect",
            Self::Move => "move",
        }
    }

    pub fn parse(value: &str) -> Option<Self> {
        match value {
            "disconnect" => Some(Self::Disconnect),
            "move" => Some(Self::Move),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct AfkSettings {
    /// Minutes without speaking before the action; 0 is off.
    pub timeout_minutes: i64,
    pub action: AfkAction,
    /// Where a move goes; a move with none set (or one that is gone) disconnects instead.
    pub channel_id: Option<ChannelId>,
}

/// Whether `minutes` is 0 (off) or inside the settable range.
pub fn afk_timeout_in_range(minutes: i64) -> bool {
    (0..=MAX_AFK_TIMEOUT_MINUTES).contains(&minutes)
}

impl Store {
    pub async fn afk_settings(&self) -> anyhow::Result<AfkSettings> {
        let row = sqlx::query!(
            r#"SELECT afk_timeout_minutes AS "minutes!: i64",
                      afk_action AS "action!: String",
                      afk_channel_id AS "channel_id: ChannelId"
               FROM space_settings WHERE id = 1"#
        )
        .fetch_optional(&self.pool)
        .await
        .context("read afk settings")?;
        Ok(row.map_or_else(AfkSettings::default, |r| AfkSettings {
            timeout_minutes: r.minutes,
            action: AfkAction::parse(&r.action).unwrap_or_default(),
            channel_id: r.channel_id,
        }))
    }

    /// The caller range-checks the timeout with [`afk_timeout_in_range`] and the channel.
    pub async fn set_afk_settings(&self, settings: AfkSettings) -> anyhow::Result<()> {
        let now = now_ms();
        let action = settings.action.as_str();
        sqlx::query!(
            "UPDATE space_settings
             SET afk_timeout_minutes = ?, afk_action = ?, afk_channel_id = ?, updated_at = ?
             WHERE id = 1",
            settings.timeout_minutes,
            action,
            settings.channel_id,
            now
        )
        .execute(&self.writer)
        .await
        .context("set afk settings")?;
        Ok(())
    }

    /// The configured AFK channel when it is still a live voice channel, else `None`.
    pub async fn afk_channel(&self) -> anyhow::Result<Option<crate::store::Channel>> {
        let Some(id) = self.afk_settings().await?.channel_id else {
            return Ok(None);
        };
        Ok(self
            .channel(id)
            .await?
            .filter(crate::store::Channel::hosts_call))
    }
}
