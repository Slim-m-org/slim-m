// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What one reader of the admin log may see, answered for every channel and category at once, so
//! the work is the same whatever a request then asks for.

use std::collections::HashMap;

use uuid::Uuid;

use super::Store;
use super::permissions::ChannelOverwrite;
use super::private_threads::narrowed;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;

/// Ids of the channels and categories a reader may see, and of those whose overrides they may read.
#[derive(Debug, Default)]
pub struct AdminAuditSight {
    pub visible: Vec<String>,
    pub overrides: Vec<String>,
}

/// A channel, deleted or not, with the live parent whose rows decide a thread and the channel,
/// deleted or not, that a private thread is under.
type ChannelRow = (
    ChannelId,
    String,
    bool,
    bool,
    Option<ChannelId>,
    Option<ChannelId>,
);

impl Store {
    /// The reader's [`AdminAuditSight`]; `None` for an administrator, who sees everything.
    pub async fn admin_audit_sight(
        &self,
        reader: UserId,
    ) -> anyhow::Result<Option<AdminAuditSight>> {
        let base = self.base_permissions(reader).await?;
        if base.contains(Permissions::ADMINISTRATOR) {
            return Ok(None);
        }
        let mut sight = AdminAuditSight::default();
        if self.is_removed(reader).await? {
            return Ok(Some(sight));
        }
        let managed = Permissions::VIEW_CHANNEL.union(Permissions::MANAGE_ROLES);
        for (id, perms, live) in self.channel_rights_with_deleted(reader).await? {
            if perms.contains(Permissions::VIEW_CHANNEL) {
                sight.visible.push(id.to_string());
            }
            if live && perms.contains(managed) {
                sight.overrides.push(id.to_string());
            }
        }
        for id in self.categories_viewable_by(reader).await? {
            sight.visible.push(id.to_string());
            if base.contains(Permissions::MANAGE_ROLES) {
                sight.overrides.push(id.to_string());
            }
        }
        Ok(Some(sight))
    }

    /// Every channel's rights for `reader`, a deleted one judged by the rows it still holds.
    async fn channel_rights_with_deleted(
        &self,
        reader: UserId,
    ) -> anyhow::Result<Vec<(ChannelId, Permissions, bool)>> {
        let channels: Vec<ChannelRow> = sqlx::query_as(
            "SELECT c.id, c.kind, c.deleted_at IS NULL, c.parent_message_id IS NOT NULL, p.id,
                    c.private_under
             FROM channels c
             LEFT JOIN messages m ON m.id = c.parent_message_id
             LEFT JOIN channels p ON p.id = m.channel_id AND p.deleted_at IS NULL",
        )
        .fetch_all(&self.pool)
        .await?;
        let rows: Vec<(Uuid, String, Uuid, i64, i64)> = sqlx::query_as(
            "SELECT channel_id, target_type, target_id, allow, deny FROM channel_overwrites",
        )
        .fetch_all(&self.pool)
        .await?;
        let mut overwrites: HashMap<Uuid, Vec<ChannelOverwrite>> = HashMap::new();
        for (channel, target_type, target_id, allow, deny) in rows {
            overwrites
                .entry(channel)
                .or_default()
                .push(ChannelOverwrite {
                    target_type,
                    target_id,
                    allow: Permissions::from_bits(allow),
                    deny: Permissions::from_bits(deny),
                });
        }
        let roles = self.load_roles(reader).await?;
        let timeout = self.timeout_deny(reader).await?;
        let gate = self.member_gate(reader).await?;
        let private = channels.iter().filter(|row| row.5.is_some());
        let private: Vec<ChannelId> = private.map(|row| row.0).collect();
        let own = self.threads_of_member(&private, reader).await?;
        let none = Vec::new();
        Ok(channels
            .into_iter()
            .map(|(id, kind, live, thread, parent, under)| {
                let judged = under.or(if thread { parent } else { Some(id) });
                // A direct message is nobody's to read here, and a thread follows its parent.
                let perms = match judged {
                    Some(judged) if kind != super::DM_CHANNEL_KIND => roles
                        .evaluate_for(reader, overwrites.get(&judged.0).unwrap_or(&none))
                        .permissions
                        .remove(timeout.union(gate.deny_in(Some(id)))),
                    _ => Permissions::NONE,
                };
                let perms = match under {
                    Some(_) => narrowed(perms, own.contains(&id)),
                    None => perms,
                };
                (id, perms, live && (!thread || parent.is_some()))
            })
            .collect())
    }
}
