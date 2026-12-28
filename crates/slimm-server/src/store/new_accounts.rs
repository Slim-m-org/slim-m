// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What `http::new_account` reads: the Space's limit, and whether an account is still new.

use anyhow::Context;

use super::{JoinPolicy, Store, now_ms};
use crate::ids::UserId;
use crate::permissions::Permissions;

/// Off, one hour, one day, three days and seven days.
pub const NEW_ACCOUNT_LIMIT_CHOICES: [i64; 5] = [0, 3_600, 86_400, 259_200, 604_800];
/// The limit where anybody may join without an invite and nothing else was chosen.
const OPEN_SPACE_DEFAULT_SECONDS: i64 = 86_400;

/// Holding any of these anywhere in the Space makes somebody one of its moderators.
const MODERATING: Permissions = Permissions::ADMINISTRATOR
    .union(Permissions::MANAGE_SERVER)
    .union(Permissions::MANAGE_ROLES)
    .union(Permissions::MANAGE_CHANNELS)
    .union(Permissions::MANAGE_MESSAGES)
    .union(Permissions::KICK_MEMBERS)
    .union(Permissions::BAN_MEMBERS);

impl Store {
    /// The limit in force, in seconds; 0 is off.
    pub async fn new_account_limit_seconds(&self) -> anyhow::Result<i64> {
        let chosen: Option<i64> =
            sqlx::query_scalar("SELECT new_account_limit_seconds FROM space_settings WHERE id = 1")
                .fetch_optional(&self.pool)
                .await
                .context("read new account limit")?
                .flatten();
        Ok(match chosen {
            Some(seconds) => seconds,
            None if self.join_policy().await? == JoinPolicy::Open => OPEN_SPACE_DEFAULT_SECONDS,
            None => 0,
        })
    }

    /// How long `user_id` is still limited, by the server's clock, or `None` when they are not.
    pub async fn new_account_seconds_left(&self, user_id: UserId) -> anyhow::Result<Option<i64>> {
        let limit = self.new_account_limit_seconds().await?;
        if limit == 0 {
            return Ok(None);
        }
        let created_at: Option<i64> = sqlx::query_scalar(
            "SELECT u.created_at FROM users u \
             WHERE u.id = ?1 AND u.is_bot = 0 AND u.is_webhook = 0 \
               AND NOT EXISTS (SELECT 1 FROM new_account_freed f WHERE f.user_id = ?1) \
               AND NOT EXISTS (SELECT 1 FROM member_roles r \
                               WHERE r.user_id = ?1 AND r.given_by_hand = 1)",
        )
        .bind(user_id)
        .fetch_optional(&self.pool)
        .await
        .context("read account age")?;
        let Some(created_at) = created_at else {
            return Ok(None);
        };
        let left_ms = created_at.saturating_add(limit * 1000) - now_ms();
        if left_ms <= 0 || self.is_moderator(user_id).await? {
            return Ok(None);
        }
        Ok(Some((left_ms + 999) / 1000))
    }

    pub async fn is_moderator(&self, user_id: UserId) -> anyhow::Result<bool> {
        let held = self.granted_base_permissions(user_id).await?;
        Ok(held.intersects(MODERATING))
    }

    /// Lifts the limits from one account for good.
    pub async fn free_new_account(&self, user_id: UserId) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "INSERT OR IGNORE INTO new_account_freed (user_id, freed_at) \
             SELECT id, ?2 FROM users WHERE id = ?1 AND deleted_at IS NULL",
        )
        .bind(user_id)
        .bind(now_ms())
        .execute(&self.writer)
        .await
        .context("free a new account")?;
        Ok(done.rows_affected() > 0)
    }

    /// Whether these two already have a direct conversation or are in a group together.
    pub async fn shares_conversation(&self, user: UserId, other: UserId) -> anyhow::Result<bool> {
        if self.has_dm_with(user, other).await? {
            return Ok(true);
        }
        sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM group_dm_members a \
                            JOIN group_dm_members b ON b.channel_id = a.channel_id \
                            JOIN channels c ON c.id = a.channel_id AND c.deleted_at IS NULL \
                            WHERE a.user_id = ? AND b.user_id = ?)",
        )
        .bind(user)
        .bind(other)
        .fetch_one(&self.pool)
        .await
        .context("read shared conversations")
    }

    /// Whether mentioning any of these role names pings members who are not moderators.
    pub async fn pings_a_crowd(&self, role_names: &[String]) -> anyhow::Result<bool> {
        Ok(self
            .roles_for_names(role_names)
            .await?
            .iter()
            .any(|role| role.mentionable && !role.permissions.intersects(MODERATING)))
    }
}
