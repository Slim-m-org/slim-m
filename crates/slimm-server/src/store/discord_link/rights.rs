// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Everything here that decides who reads a channel.

use std::collections::HashMap;

use slimm_discord::ids::Snowflake;
use uuid::Uuid;

use crate::ids::{ChannelCategoryId, ChannelId, RoleId, UserId};
use crate::permissions::{Overwrite, Permissions, evaluate};
use crate::store::discord_import::{from_column, to_column};
use crate::store::{ChannelOverwrite, Store};

/// Somebody a rule of the channel names, on either side.
#[derive(Debug, Clone, Default)]
pub(crate) struct Somebody {
    pub user: Option<UserId>,
    pub there: Option<Snowflake>,
    /// Whether they have an account of their own here, so that `roles` are what they hold.
    pub is_member: bool,
    pub roles: Vec<RoleId>,
    pub roles_there: Vec<Snowflake>,
}

#[derive(Debug, Clone, Default)]
pub(crate) struct Sight {
    pub everyone: Uuid,
    /// Every role with its rights in the whole Space, everyone's as well.
    pub roles: HashMap<Uuid, Permissions>,
    of_roles: HashMap<Uuid, Overwrite>,
    of_people: HashMap<Uuid, Overwrite>,
    pub people: Vec<Somebody>,
}

impl Sight {
    /// What somebody with these roles may do in the channel, by the evaluator everything uses.
    pub(crate) fn rights(&self, user: Option<UserId>, roles: &[Uuid]) -> Permissions {
        let of = |role: &Uuid| self.roles.get(role).copied().unwrap_or(Permissions::NONE);
        let held: Vec<_> = roles.iter().map(of).collect();
        let rules: Vec<_> = roles
            .iter()
            .filter_map(|role| self.of_roles.get(role).copied())
            .collect();
        evaluate(
            of(&self.everyone),
            &held,
            self.of_roles.get(&self.everyone).copied(),
            &rules,
            user.and_then(|user| self.of_people.get(&user.0).copied()),
        )
    }

    pub(crate) fn rule_of(&self, role: Uuid) -> Overwrite {
        self.of_roles.get(&role).copied().unwrap_or(Overwrite {
            allow: Permissions::NONE,
            deny: Permissions::NONE,
        })
    }
}

impl Store {
    /// `named` are the people the rules on Discord speak of.
    pub(crate) async fn discord_sight(
        &self,
        channel: ChannelId,
        named: &[Snowflake],
    ) -> anyhow::Result<Sight> {
        let rules = self.channel_overwrites(channel).await?;
        self.sight_by(rules, named).await
    }

    /// The same for a category, whose name is all there is to read of it.
    pub(crate) async fn discord_sight_of_category(
        &self,
        category: ChannelCategoryId,
        named: &[Snowflake],
    ) -> anyhow::Result<Sight> {
        let rules = self.category_overwrites(category).await?;
        self.sight_by(rules, named).await
    }

    async fn sight_by(
        &self,
        rules: Vec<ChannelOverwrite>,
        named: &[Snowflake],
    ) -> anyhow::Result<Sight> {
        let mut sight = Sight::default();
        let roles: Vec<(Uuid, Permissions, bool)> =
            sqlx::query_as("SELECT id, permissions, is_everyone FROM roles")
                .fetch_all(&self.pool)
                .await?;
        for (id, rights, is_everyone) in roles {
            if is_everyone {
                sight.everyone = id;
            }
            sight.roles.insert(id, rights);
        }
        for rule in rules {
            let table = match rule.target_type.as_str() {
                "role" => &mut sight.of_roles,
                _ => &mut sight.of_people,
            };
            let of = Overwrite {
                allow: rule.allow,
                deny: rule.deny,
            };
            table.insert(rule.target_id, of);
        }
        let users: Vec<UserId> = sight.of_people.keys().map(|id| UserId(*id)).collect();
        for user in users {
            sight.people.push(self.somebody(Some(user), None).await?);
        }
        for there in named {
            if !sight.people.iter().any(|one| one.there == Some(*there)) {
                sight.people.push(self.somebody(None, Some(*there)).await?);
            }
        }
        Ok(sight)
    }

    async fn somebody(
        &self,
        user: Option<UserId>,
        there: Option<Snowflake>,
    ) -> anyhow::Result<Somebody> {
        type Row = (Option<UserId>, Option<i64>, bool, Option<String>);
        // Who linked an account is a member, whatever account was made for them before.
        let row: Option<Row> = sqlx::query_as(
            "SELECT u.id, COALESCE(p.snowflake, CAST(l.external_id AS INTEGER)), u.is_webhook = 0, COALESCE(k.roles, p.roles)
               FROM users u
               LEFT JOIN discord_people l ON l.user_id = u.id
               LEFT JOIN imported_people p ON p.user_id = u.id OR p.snowflake = CAST(l.external_id AS INTEGER)
               LEFT JOIN discord_link_people k ON k.snowflake = COALESCE(p.snowflake, CAST(l.external_id AS INTEGER))
              WHERE u.id = ?1 OR (?2 IS NOT NULL AND (l.external_id = CAST(?2 AS TEXT) OR p.snowflake = ?2))
              ORDER BY u.is_webhook LIMIT 1",
        )
        .bind(user)
        .bind(there.map(to_column))
        .fetch_optional(&self.pool)
        .await?;
        let Some((found, number, is_member, roles)) = row else {
            return Ok(Somebody {
                user,
                there,
                ..Somebody::default()
            });
        };
        let roles: Vec<u64> = roles
            .map(|roles| serde_json::from_str(&roles))
            .transpose()?
            .unwrap_or_default();
        let held = sqlx::query_scalar("SELECT role_id FROM member_roles WHERE user_id = ?")
            .bind(found)
            .fetch_all(&self.pool)
            .await?;
        Ok(Somebody {
            user: found,
            there: number.map(from_column).or(there),
            is_member,
            roles: held,
            roles_there: roles.into_iter().map(Snowflake).collect(),
        })
    }
}

#[cfg(test)]
impl Sight {
    /// For tests: roles with their rights, and which of them see the channel by a rule.
    pub(crate) fn made_of(
        everyone: Uuid,
        roles: &[(Uuid, Permissions)],
        rules: &[(Uuid, bool)],
    ) -> Self {
        let rule = |sees: bool| match sees {
            true => (Permissions::VIEW_CHANNEL, Permissions::NONE),
            false => (Permissions::NONE, Permissions::VIEW_CHANNEL),
        };
        let of_roles = rules.iter().map(|(role, sees)| {
            let (allow, deny) = rule(*sees);
            (*role, Overwrite { allow, deny })
        });
        Self {
            everyone,
            roles: roles.iter().copied().collect(),
            of_roles: of_roles.collect(),
            ..Self::default()
        }
    }
}
