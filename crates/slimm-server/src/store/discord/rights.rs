// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Rights Discord tells apart and this server does not, kept beside the bot they were approved
//! for. Only the Discord-compatible API honours them; see docs/discord-compat/design.md, "Rights
//! kept beside a bot".

use std::collections::HashMap;

use serde::{Deserialize, Serialize};
use slimm_discord::permissions::{MANAGE_THREADS, MANAGE_WEBHOOKS};
use sqlx::SqliteConnection;

use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::Store;
use crate::store::permissions::RoleContext;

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

    /// Whether somebody who holds `held` may leave a bot with these, when it has `before` now:
    /// nobody gives what they lack, but what is there already may stay.
    pub fn may_be_given(self, before: Self, held: Permissions) -> bool {
        let mut rights = self.list().into_iter();
        rights.all(|right| before.has(right) || held.contains(right.covered_by()))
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

    /// Whether this bot may manage webhooks through the Discord-compatible API: with the right that
    /// covers it here, or one approved for it.
    pub async fn manages_webhooks(&self, bot: UserId) -> anyhow::Result<bool> {
        let covered = Permissions::MANAGE_SERVER;
        if self.base_permissions(bot).await?.contains(covered) {
            return Ok(true);
        }
        let rights = self.discord_rights(bot).await?;
        let withheld = self.member_deny(bot, None).await?;
        Ok(rights.has(DiscordRight::ManageWebhooks) && !withheld.contains(covered))
    }

    /// Whether this bot may manage the threads of a channel it sees, or this thread, through that
    /// API: with Manage Channels there, or one approved for it. An overwrite that denies the bot
    /// Manage Channels denies the approved right too, and a private thread is beyond it.
    pub async fn manages_threads(&self, bot: UserId, id: ChannelId) -> anyhow::Result<bool> {
        let held = self.permissions_in_channel(bot, id).await?;
        let covered = Permissions::MANAGE_CHANNELS;
        if held.contains(covered) {
            return Ok(true);
        }
        let channel = self.channel(id).await?;
        let Some(channel) = channel.filter(|channel| channel.private_under.is_none()) else {
            return Ok(false);
        };
        let withheld = self.member_deny(bot, Some(id)).await?;
        if !held.contains(Permissions::VIEW_CHANNEL) || withheld.contains(covered) {
            return Ok(false);
        }
        let Some(place) = self.permission_channel(channel).await? else {
            return Ok(false);
        };
        let mut roles = self.load_roles(bot).await?;
        self.approve_for_threads(&mut roles, bot).await?;
        let rows = self.channel_overwrites(place.id).await?;
        Ok(roles.evaluate_for(bot, &rows).manages_threads)
    }

    /// Lets `roles` say whether `user` was approved for Manage Threads.
    pub(in crate::store) async fn approve_for_threads(
        &self,
        roles: &mut RoleContext,
        user: UserId,
    ) -> anyhow::Result<()> {
        let rights = self.discord_rights(user).await?;
        roles.approved_for_threads = rights.has(DiscordRight::ManageThreads);
        Ok(())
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
