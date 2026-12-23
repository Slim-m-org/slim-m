// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Rights Discord tells apart and this server does not, kept beside the bot they were approved
//! for. Only the Discord-compatible API honours them; see docs/discord-compat/design.md, "Rights
//! kept beside a bot".

use std::collections::HashMap;

use serde::{Deserialize, Serialize};
use slimm_discord::permissions::{MANAGE_THREADS, MANAGE_WEBHOOKS};
use sqlx::SqliteConnection;
use uuid::Uuid;

use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::Store;

/// One of them, as the bots routes name it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DiscordRight {
    ManageWebhooks,
    ManageThreads,
}

impl DiscordRight {
    const ALL: [Self; 2] = [Self::ManageWebhooks, Self::ManageThreads];

    const fn bit(self) -> u64 {
        match self {
            Self::ManageWebhooks => MANAGE_WEBHOOKS,
            Self::ManageThreads => MANAGE_THREADS,
        }
    }

    /// The right of this server that covers it, without which nobody gives it to a bot.
    pub const fn covered_by(self) -> Permissions {
        match self {
            Self::ManageWebhooks => Permissions::MANAGE_SERVER,
            Self::ManageThreads => Permissions::MANAGE_CHANNELS,
        }
    }

    const fn words(self) -> &'static str {
        match self {
            Self::ManageWebhooks => "Manage Webhooks",
            Self::ManageThreads => "Manage Threads",
        }
    }
}

/// Which of them one bot was approved for.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct DiscordRights(u64);

impl DiscordRights {
    pub fn has(self, right: DiscordRight) -> bool {
        self.0 & right.bit() != 0
    }

    /// Discord's bits.
    pub const fn bits(self) -> u64 {
        self.0
    }

    pub fn list(self) -> Vec<DiscordRight> {
        let all = DiscordRight::ALL.into_iter();
        all.filter(|right| self.has(*right)).collect()
    }

    fn of_row(rights: i64) -> Self {
        let stored = u64::try_from(rights).unwrap_or(0);
        let known = DiscordRight::ALL.into_iter();
        known.filter(|right| stored & right.bit() != 0).collect()
    }

    /// What the moderation log says of them.
    pub(in crate::store) fn told(self) -> String {
        let words: Vec<&str> = self.list().into_iter().map(DiscordRight::words).collect();
        match words.is_empty() {
            true => "rights for Discord's API: none".to_owned(),
            false => format!("rights for Discord's API: {}", words.join(", ")),
        }
    }
}

impl FromIterator<DiscordRight> for DiscordRights {
    fn from_iter<I: IntoIterator<Item = DiscordRight>>(all: I) -> Self {
        Self(all.into_iter().fold(0, |bits, right| bits | right.bit()))
    }
}

/// Stores what a bot was approved for; nothing drops the row.
pub(in crate::store) async fn keep_discord_rights(
    conn: &mut SqliteConnection,
    bot: UserId,
    rights: DiscordRights,
) -> sqlx::Result<()> {
    let bits = i64::try_from(rights.0).unwrap_or(0);
    let done = match bits {
        0 => sqlx::query("DELETE FROM discord_bot_rights WHERE user_id = ?").bind(bot),
        bits => sqlx::query(
            "INSERT INTO discord_bot_rights (user_id, rights) VALUES (?, ?)
             ON CONFLICT(user_id) DO UPDATE SET rights = excluded.rights",
        )
        .bind(bot)
        .bind(bits),
    };
    done.execute(&mut *conn).await?;
    Ok(())
}

pub(in crate::store) async fn kept_discord_rights(
    conn: &mut SqliteConnection,
    bot: UserId,
) -> sqlx::Result<DiscordRights> {
    let row = sqlx::query_scalar("SELECT rights FROM discord_bot_rights WHERE user_id = ?");
    let row: Option<i64> = row.bind(bot).fetch_optional(&mut *conn).await?;
    Ok(DiscordRights::of_row(row.unwrap_or(0)))
}

impl Store {
    pub async fn discord_rights(&self, bot: UserId) -> anyhow::Result<DiscordRights> {
        let mut conn = self.pool.acquire().await?;
        Ok(kept_discord_rights(&mut conn, bot).await?)
    }

    /// Those of every bot that has any.
    pub async fn all_discord_rights(&self) -> anyhow::Result<HashMap<UserId, DiscordRights>> {
        let rows = sqlx::query_as("SELECT user_id, rights FROM discord_bot_rights");
        let rows: Vec<(UserId, i64)> = rows.fetch_all(&self.pool).await?;
        let rows = rows.into_iter();
        Ok(rows
            .map(|(bot, bits)| (bot, DiscordRights::of_row(bits)))
            .collect())
    }

    /// Whether this bot may manage webhooks there: an administrator, or one approved for it.
    pub async fn manages_webhooks(&self, bot: UserId) -> anyhow::Result<bool> {
        if self.is_administrator(bot).await? {
            return Ok(true);
        }
        let withheld = self.member_deny(bot, None).await?;
        let rights = self.discord_rights(bot).await?;
        Ok(rights.has(DiscordRight::ManageWebhooks)
            && !withheld.contains(Permissions::MANAGE_SERVER))
    }

    /// Whether this bot may manage the threads of a channel it sees, or this thread: an
    /// administrator, or one approved for it. An overwrite there that denies the bot Manage
    /// Channels denies this too, and a private thread takes that right besides.
    pub async fn manages_threads(&self, bot: UserId, id: ChannelId) -> anyhow::Result<bool> {
        if self.is_administrator(bot).await? {
            return Ok(true);
        }
        if !self
            .discord_rights(bot)
            .await?
            .has(DiscordRight::ManageThreads)
        {
            return Ok(false);
        }
        let Some(channel) = self.channel(id).await? else {
            return Ok(false);
        };
        let is_private = channel.private_under.is_some();
        let needed = Permissions::MANAGE_CHANNELS;
        if is_private && !self.has_permission(bot, id, needed).await? {
            return Ok(false);
        }
        let Some(place) = self.permission_channel(channel).await? else {
            return Ok(false);
        };
        let withheld = self.member_deny(bot, Some(id)).await?;
        let held = self.roles_held(bot).await?;
        let rows = self.channel_overwrites(place.id).await?;
        let is_denied = rows.iter().any(|row| {
            let is_theirs = match row.target_type.as_str() {
                "role" => held.contains(&row.target_id),
                _ => row.target_id == bot.0,
            };
            is_theirs && row.deny.contains(needed)
        });
        Ok(!is_denied && !withheld.contains(needed))
    }

    /// The roles somebody has, the one everybody has among them.
    pub async fn roles_held(&self, user: UserId) -> anyhow::Result<Vec<Uuid>> {
        let roles = self.load_roles(user).await?;
        Ok(roles
            .role_ids
            .into_iter()
            .chain(roles.everyone_id)
            .collect())
    }

    async fn is_administrator(&self, user: UserId) -> anyhow::Result<bool> {
        let held = self.base_permissions(user).await?;
        Ok(held.contains(Permissions::ADMINISTRATOR))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_two_rights_are_read_from_a_row() {
        assert_eq!(DiscordRights::of_row(-1), DiscordRights::default());
        let both = DiscordRights::of_row(i64::MAX);
        assert_eq!(both.list(), DiscordRight::ALL);
        assert_eq!(both.bits(), 1 << 29 | 1 << 34);
    }
}
