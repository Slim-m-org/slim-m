// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whether a channel here is open to people who may not read it on Discord any more.

use std::collections::HashMap;

use slimm_discord::ids::Snowflake;
use slimm_discord::reach::Lost;
use uuid::Uuid;

use super::rules::target;
use super::structure::Laying;
use crate::ids::{ChannelId, UserId};
use crate::permissions::{Overwrite, Permissions, evaluate};
use crate::store::Store;

const VIEW: Permissions = Permissions::VIEW_CHANNEL;

/// What decides who sees a channel here.
struct Here {
    everyone: Uuid,
    roles: HashMap<Uuid, Permissions>,
    rules: HashMap<Uuid, Overwrite>,
    /// Some single person is let in.
    lets_a_person_in: bool,
}

/// Roles that may not read on Discord what they could before.
struct LostRoles {
    roles: Vec<Uuid>,
    kept_out: Vec<Uuid>,
}

impl Here {
    /// Whether somebody with this role and no other sees the channel.
    fn is_open_to(&self, role: Uuid) -> bool {
        let rights = |role| self.roles.get(role).copied();
        // A role that was deleted here lets nobody in.
        let (Some(all), Some(own)) = (rights(&self.everyone), rights(&role)) else {
            return false;
        };
        let rule = self.rules.get(&role).filter(|_| role != self.everyone);
        let rule: Vec<Overwrite> = rule.copied().into_iter().collect();
        let of_everyone = self.rules.get(&self.everyone).copied();
        evaluate(all, &[own], of_everyone, &rule, None).contains(VIEW)
    }

    /// Whether anybody whom this keeps out on Discord sees the channel here.
    fn is_open_to_any(&self, lost: &LostRoles) -> bool {
        let is_kept_out = |role: &Uuid| {
            let rule = self.rules.get(role);
            rule.is_some_and(|rule| rule.deny.contains(VIEW)) || !self.roles.contains_key(role)
        };
        lost.roles.iter().any(|role| self.is_open_to(*role))
            // Whoever has such a role can come in by any other one, unless this one keeps them out.
            || (!lost.kept_out.iter().all(is_kept_out)
                && (self.lets_a_person_in || self.roles.keys().any(|role| self.is_open_to(*role))))
    }
}

impl Store {
    /// Whether a channel here is open to somebody who lost sight of it on Discord. A rule for
    /// somebody who is not here yet follows Discord, since it is nobody's decision here.
    pub(crate) async fn is_open_to_who_lost(
        &self,
        channel: ChannelId,
        lost: &Lost,
        laying: &Laying<'_>,
    ) -> anyhow::Result<bool> {
        if *lost == Lost::default() {
            return Ok(false);
        }
        let mut roles = self.ids_here((true, &lost.roles), laying).await?;
        if lost.everyone {
            roles.push(laying.everyone.1.0);
        }
        let kept_out = self.ids_here((true, &lost.roles_kept_out), laying).await?;
        let here = self.what_decides(channel, laying.everyone.1.0).await?;
        if here.is_open_to_any(&LostRoles { roles, kept_out }) {
            return Ok(true);
        }
        for person in self.ids_here((false, &lost.people), laying).await? {
            let person = UserId(person);
            if self
                .follow_discord(channel, person, Permissions::NONE)
                .await?
            {
                continue;
            }
            // Their own rule lets them in past every other, which is what they lost.
            let is_let_in: bool = sqlx::query_scalar(
                "SELECT EXISTS (SELECT 1 FROM channel_overwrites
                  WHERE channel_id = ? AND target_type = 'member' AND target_id = ? AND allow & ? != 0)",
            )
            .bind(channel)
            .bind(person)
            .bind(VIEW.bits())
            .fetch_one(&self.pool)
            .await?;
            if is_let_in {
                return Ok(true);
            }
        }
        for person in self
            .ids_here((false, &lost.people_kept_out), laying)
            .await?
        {
            let person = UserId(person);
            if !self.follow_discord(channel, person, VIEW).await?
                && self.has_permission(person, channel, VIEW).await?
            {
                return Ok(true);
            }
        }
        Ok(false)
    }

    async fn ids_here(
        &self,
        (is_role, ids): (bool, &[Snowflake]),
        laying: &Laying<'_>,
    ) -> anyhow::Result<Vec<Uuid>> {
        let mut conn = self.pool.acquire().await?;
        let mut here = Vec::with_capacity(ids.len());
        for id in ids {
            let about = (is_role, *id);
            let (_, id) = target(&mut conn, about, laying.everyone, laying.key).await?;
            here.push(id);
        }
        Ok(here)
    }

    async fn what_decides(&self, channel: ChannelId, everyone: Uuid) -> anyhow::Result<Here> {
        let roles: Vec<(Uuid, i64)> = sqlx::query_as("SELECT id, permissions FROM roles")
            .fetch_all(&self.pool)
            .await?;
        let rules: Vec<(Uuid, i64, i64)> = sqlx::query_as(
            "SELECT target_id, allow, deny FROM channel_overwrites WHERE channel_id = ? AND target_type = 'role'",
        )
        .bind(channel)
        .fetch_all(&self.pool)
        .await?;
        let lets_a_person_in = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM channel_overwrites
              WHERE channel_id = ? AND target_type = 'member' AND allow & ? != 0)",
        )
        .bind(channel)
        .bind(VIEW.bits())
        .fetch_one(&self.pool)
        .await?;
        let rule = |allow, deny| Overwrite {
            allow: Permissions::from_bits(allow),
            deny: Permissions::from_bits(deny),
        };
        Ok(Here {
            everyone,
            roles: roles
                .into_iter()
                .map(|(id, rights)| (id, Permissions::from_bits(rights)))
                .collect(),
            rules: rules
                .into_iter()
                .map(|(id, allow, deny)| (id, rule(allow, deny)))
                .collect(),
            lets_a_person_in,
        })
    }

    /// Takes the sight of a channel from a copied person, for when they claim their account, and
    /// denies them `denied`. False for a member, about whom it is not for Discord to decide.
    async fn follow_discord(
        &self,
        channel: ChannelId,
        person: UserId,
        denied: Permissions,
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let is_member: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM users WHERE id = ? AND is_webhook = 0 AND deleted_at IS NULL)",
        )
        .bind(person)
        .fetch_one(&mut *tx)
        .await?;
        if !is_member {
            sqlx::query(
                "INSERT INTO channel_overwrites (channel_id, target_type, target_id, allow, deny)
                 VALUES (?1, 'member', ?2, 0, ?4)
                 ON CONFLICT DO UPDATE SET allow = allow & ~?3, deny = deny | ?4",
            )
            .bind(channel)
            .bind(person)
            .bind(VIEW.bits())
            .bind(denied.bits())
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await?;
        Ok(!is_member)
    }
}

#[cfg(test)]
#[path = "openness_table.rs"]
mod table;
