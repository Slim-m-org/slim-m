// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who writes: what somebody here is called on Discord, and what they may do there.

use slimm_discord::ids::{Kind, Snowflake};
use sqlx::Row;
use uuid::Uuid;

use crate::ids::{RoleId, UserId};
use crate::store::Store;
use crate::store::discord_import::from_column;

/// The author of a message here, as Discord should show them.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct Writer {
    pub name: String,
    /// Their picture here, by the time it was set.
    pub picture: Option<i64>,
    /// Their Discord account, when they linked one and so proved that it is theirs.
    pub discord: Option<Snowflake>,
    /// Who they are there, also when only an administrator here says so. It can keep them from
    /// something, and never gives them a name or a right there.
    pub known_as: Option<Snowflake>,
    /// Whether they are on that server now, as far as anybody asked.
    pub is_there: bool,
    /// Their name and picture on that server.
    pub name_there: Option<String>,
    pub picture_there: Option<String>,
    /// Their roles there, when they linked an account.
    pub roles_there: Vec<Snowflake>,
    pub is_banned_there: bool,
    /// A bot or a webhook here.
    pub is_program: bool,
}

impl Store {
    pub(crate) async fn discord_writer(&self, user: UserId) -> anyhow::Result<Option<Writer>> {
        let row = sqlx::query(
            "SELECT COALESCE(n.nickname, u.display_name) AS name, u.avatar_updated_at AS picture, l.external_id, d.external_id AS known_as,
                    p.name AS name_there, p.avatar, p.roles, COALESCE(p.is_member, 0) AS is_there,
                    COALESCE(p.is_banned, 0) AS is_banned,
                    (u.is_webhook OR u.is_bot) AS is_program
               FROM users u
               LEFT JOIN member_nicknames n ON n.user_id = u.id
               LEFT JOIN linked_accounts l ON l.user_id = u.id AND l.provider = 'discord'
               LEFT JOIN discord_people d ON d.user_id = u.id
               LEFT JOIN discord_link_people p ON p.snowflake = CAST(d.external_id AS INTEGER)
              WHERE u.id = ? AND u.deleted_at IS NULL",
        )
        .bind(user)
        .fetch_optional(&self.pool)
        .await?;
        let Some(row) = row else { return Ok(None) };
        let discord: Option<String> = row.try_get("external_id")?;
        let known_as: Option<String> = row.try_get("known_as")?;
        let roles: Option<String> = row.try_get("roles")?;
        let roles: Vec<u64> = roles
            .map(|roles| serde_json::from_str(&roles))
            .transpose()?
            .unwrap_or_default();
        Ok(Some(Writer {
            name: row.try_get("name")?,
            picture: row.try_get("picture")?,
            discord: discord.as_deref().and_then(Snowflake::parse),
            known_as: known_as.as_deref().and_then(Snowflake::parse),
            is_there: row.try_get("is_there")?,
            name_there: row.try_get("name_there")?,
            picture_there: row.try_get("avatar")?,
            roles_there: roles.into_iter().map(Snowflake).collect(),
            is_banned_there: row.try_get("is_banned")?,
            is_program: row.try_get("is_program")?,
        }))
    }

    /// The roles somebody holds here that came from Discord, by their number there.
    pub(crate) async fn discord_roles_held(
        &self,
        user: UserId,
        key: &[u8; 32],
    ) -> anyhow::Result<Vec<Snowflake>> {
        let roles: Vec<RoleId> =
            sqlx::query_scalar("SELECT role_id FROM member_roles WHERE user_id = ?")
                .bind(user)
                .fetch_all(&self.pool)
                .await?;
        let number = |role: RoleId| number_of(role.0, Kind::Role, key);
        Ok(roles.into_iter().filter_map(number).collect())
    }

    /// Members here who linked an account of this list, for mentions: name and number there.
    pub(crate) async fn discord_members(&self) -> anyhow::Result<Vec<(String, Snowflake, UserId)>> {
        let rows: Vec<(String, i64, UserId)> = sqlx::query_as(
            "SELECT u.username, CAST(l.external_id AS INTEGER), u.id FROM linked_accounts l
               JOIN users u ON u.id = l.user_id
              WHERE l.provider = 'discord' AND u.is_webhook = 0 AND u.deleted_at IS NULL",
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(rows
            .into_iter()
            .map(|(name, id, user)| (name, from_column(id), user))
            .collect())
    }

    /// The number on Discord of whoever wrote something here, for an answer to it. A webhook has
    /// none that could be pinged.
    pub(crate) async fn discord_number_of_author(
        &self,
        author: UserId,
    ) -> anyhow::Result<Option<Snowflake>> {
        let number: Option<i64> = sqlx::query_scalar(
            "SELECT snowflake FROM imported_people WHERE user_id = ?1 AND is_webhook = 0
             UNION ALL
             SELECT CAST(external_id AS INTEGER) FROM discord_people WHERE user_id = ?1
             LIMIT 1",
        )
        .bind(author)
        .fetch_optional(&self.pool)
        .await?;
        Ok(number.map(from_column))
    }

    /// Whether somebody's account here is gone, or they asked to be left out of everything from
    /// Discord. Their deletes never wait.
    pub(crate) async fn is_leaving(&self, author: Option<UserId>) -> anyhow::Result<bool> {
        let Some(author) = author else {
            return Ok(true);
        };
        let live: Option<bool> =
            sqlx::query_scalar("SELECT deleted_at IS NULL FROM users WHERE id = ?")
                .bind(author)
                .fetch_optional(&self.pool)
                .await?;
        Ok(!live.unwrap_or(false))
    }
}

/// The Discord number an id here was made from.
pub(crate) fn number_of(id: Uuid, kind: Kind, key: &[u8; 32]) -> Option<Snowflake> {
    Snowflake::from_uuid(id).filter(|number| number.is_imported(id, kind, key))
}
