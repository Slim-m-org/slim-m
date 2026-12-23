// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What somebody may do, in Discord's bits. They follow from the roles, but for Manage Webhooks and
//! Manage Threads, which a bot can also hold beside them. Libraries work rights out from the roles
//! and a channel's overwrites, so one of the bot's roles has to show those.

use std::collections::HashMap;

use slimm_discord::permissions;

use super::View;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::{DiscordRights, Role};

impl View {
    async fn bot_rights(&self) -> anyhow::Result<&HashMap<UserId, DiscordRights>> {
        let read = || self.store().all_discord_rights();
        self.common.bot_rights.get_or_try_init(read).await
    }

    async fn approved(&self, bot: UserId) -> anyhow::Result<u64> {
        let all = self.bot_rights().await?;
        Ok(all.get(&bot).map_or(0, |rights| rights.bits()))
    }

    /// The bits of a role, as this bot is to read them.
    pub(super) async fn role_bits(&self, role: &Role) -> anyhow::Result<u64> {
        let bits = permissions::to_discord(role.permissions.bits());
        if let Some(bot) = role.managed_bot_id {
            return Ok(bits | self.approved(bot).await?);
        }
        // A bot approved for nothing but these has no role of its own to show them.
        let mut all = self.roles().await?.iter();
        let has_own = all.any(|one| one.managed_bot_id == Some(self.bot()));
        Ok(match role.is_bots_role && !has_own {
            true => bits | self.approved(self.bot()).await?,
            false => bits,
        })
    }

    /// What `held` is in Discord's bits for this person or bot, in the whole server or there.
    pub(crate) async fn rights_shown(
        &self,
        who: UserId,
        held: Permissions,
        there: Option<ChannelId>,
    ) -> anyhow::Result<u64> {
        let bits = held.bits();
        if !self.store().is_bot(who).await? {
            return Ok(permissions::resolved(bits));
        }
        let mut approved = self.approved(who).await?;
        if let Some(channel) = there
            && !self.store().manages_threads(who, channel).await?
        {
            approved &= !permissions::MANAGE_THREADS;
        }
        Ok(permissions::resolved(bits) | approved)
    }
}
