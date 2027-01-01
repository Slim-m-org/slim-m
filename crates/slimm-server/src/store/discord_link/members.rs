// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who people are on that server now: their name, roles and ban, by Discord's number.

use std::collections::HashSet;

use slimm_discord::ids::Snowflake;

use crate::store::discord_import::{from_column, to_column};
use crate::store::{Store, now_ms};

/// A membership as Discord tells of it.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct Membership {
    pub name: String,
    pub avatar: Option<String>,
    pub roles: Vec<u64>,
}

impl Store {
    /// Takes over what the copy knows. Whoever linked their account is not in it.
    pub(crate) async fn fill_discord_link_people(&self) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO discord_link_people (snowflake, is_member, name, avatar, roles, is_banned)
             SELECT snowflake, joined_at IS NOT NULL, COALESCE(nickname, display_name), avatar, roles, is_banned
               FROM imported_people WHERE is_webhook = 0
             ON CONFLICT DO NOTHING",
        )
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Somebody is on that server, with this name and these roles.
    pub(crate) async fn save_discord_membership(
        &self,
        person: Snowflake,
        now: &Membership,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO discord_link_people (snowflake, is_member, name, avatar, roles) VALUES (?, 1, ?, ?, ?)
             ON CONFLICT DO UPDATE SET is_member = 1, name = excluded.name, avatar = excluded.avatar, roles = excluded.roles",
        )
        .bind(to_column(person))
        .bind(&now.name)
        .bind(&now.avatar)
        .bind(serde_json::to_string(&now.roles)?)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Somebody is not on that server, so they have no name and no roles there.
    pub(crate) async fn is_not_on_discord(&self, person: Snowflake) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO discord_link_people (snowflake, is_member) VALUES (?, 0)
             ON CONFLICT DO UPDATE SET is_member = 0, name = '', avatar = NULL, roles = '[]'",
        )
        .bind(to_column(person))
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    pub(crate) async fn banned_on_discord(&self, person: Snowflake) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO discord_link_people (snowflake, is_member, is_banned) VALUES (?, 0, 1)
             ON CONFLICT DO UPDATE SET is_banned = 1",
        )
        .bind(to_column(person))
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Whether somebody of Discord is banned or timed out here, by any account that ever counted
    /// as theirs. `discord_people` is not asked: a ban takes somebody out of it.
    pub(crate) async fn is_silenced_here(&self, person: Snowflake) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar(
            "WITH them (user_id) AS (
                 SELECT user_id FROM linked_accounts
                  WHERE provider = 'discord' AND CAST(external_id AS INTEGER) = ?1
                 UNION SELECT user_id FROM discord_vouched WHERE snowflake = ?1
                 UNION SELECT user_id FROM discord_members WHERE snowflake = ?1
                 UNION SELECT user_id FROM imported_people WHERE snowflake = ?1)
             SELECT EXISTS (SELECT 1 FROM them JOIN space_removals USING (user_id) WHERE may_return = 0)
                 OR EXISTS (SELECT 1 FROM them JOIN member_timeouts USING (user_id) WHERE until > ?2)",
        )
        .bind(to_column(person))
        .bind(now_ms())
        .fetch_one(&self.pool)
        .await?)
    }

    pub(crate) async fn is_banned_on_discord(&self, person: Snowflake) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM discord_link_people WHERE snowflake = ? AND is_banned = 1)",
        )
        .bind(to_column(person))
        .fetch_one(&self.pool)
        .await?)
    }

    /// Discord let somebody back in.
    pub(crate) async fn unban_discord_person(&self, person: Snowflake) -> anyhow::Result<()> {
        for sql in [
            "UPDATE discord_link_people SET is_banned = 0 WHERE snowflake = ?",
            "UPDATE imported_people SET is_banned = 0 WHERE snowflake = ?",
        ] {
            sqlx::query(sql)
                .bind(to_column(person))
                .execute(&self.writer)
                .await?;
        }
        Ok(())
    }

    /// Everybody who counts as banned there.
    pub(crate) async fn all_banned_on_discord(&self) -> anyhow::Result<HashSet<Snowflake>> {
        let ids: Vec<i64> =
            sqlx::query_scalar("SELECT snowflake FROM discord_link_people WHERE is_banned = 1")
                .fetch_all(&self.pool)
                .await?;
        Ok(ids.into_iter().map(from_column).collect())
    }

    /// Somebody left the server there, so their roles there are gone.
    pub(crate) async fn discord_person_left(&self, person: Snowflake) -> anyhow::Result<()> {
        self.is_not_on_discord(person).await?;
        sqlx::query("UPDATE imported_people SET roles = '[]' WHERE snowflake = ?")
            .bind(to_column(person))
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Everybody the link knows something about.
    pub(crate) async fn known_on_discord(&self) -> anyhow::Result<Vec<Snowflake>> {
        let ids: Vec<i64> = sqlx::query_scalar("SELECT snowflake FROM discord_link_people")
            .fetch_all(&self.pool)
            .await?;
        Ok(ids.into_iter().map(from_column).collect())
    }

    /// Somebody asked to be left out.
    pub(crate) async fn forget_on_discord(&self, person: Snowflake) -> anyhow::Result<()> {
        sqlx::query("DELETE FROM discord_link_people WHERE snowflake = ?")
            .bind(to_column(person))
            .execute(&self.writer)
            .await?;
        Ok(())
    }
}
