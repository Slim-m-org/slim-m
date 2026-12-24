// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Invites. Natively one leads into the server and not into a channel, so it is shown with the
//! channel it was made for, or else the first one the bot sees.

use slimm_discord::channel::{CATEGORY, Channel as WireChannel};
use slimm_discord::invite::{
    Invite as WireInvite, InviteChannel, InviteGuild, InviteRole, InviteTerms,
};
use slimm_discord::time::iso;

use super::View;
use crate::discord::native::dto::Invite;
use crate::ids::{ChannelId, RoleId, UserId};

impl View {
    /// What everybody is shown who has the code.
    pub(crate) async fn invite(&self, invite: &Invite) -> anyhow::Result<WireInvite> {
        let guild = self.guild().await?;
        let inviter = match invite.created_by {
            Some(maker) => self.user(UserId(maker)).await?,
            None => None,
        };
        Ok(WireInvite {
            code: invite.code.clone(),
            expires_at: invite.expires_at.map(iso),
            guild_id: guild.id,
            guild: InviteGuild::from(guild),
            channel: self.invite_channel(invite.channel_id).await?,
            inviter,
            ..WireInvite::default()
        })
    }

    /// The same with what its managers know of it beside.
    pub(crate) async fn managed_invite(&self, invite: &Invite) -> anyhow::Result<WireInvite> {
        let mut roles = Vec::new();
        if let Some(given) = invite.role_grant {
            let given = self.ids().role(RoleId(given)).await?;
            let all = self.all_roles().await?;
            roles.extend(
                all.iter()
                    .filter(|role| role.id == given)
                    .map(InviteRole::from),
            );
        }
        let life = invite.expires_at.map_or(0, |at| at - invite.created_at);
        Ok(WireInvite {
            roles,
            terms: Some(InviteTerms {
                uses: invite.uses,
                max_uses: invite.max_uses.unwrap_or(0),
                // Rounded, because the end was reckoned a moment before the invite was made.
                max_age: (life + 500) / 1000,
                temporary: false,
                created_at: iso(invite.created_at),
            }),
            ..self.invite(invite).await?
        })
    }

    async fn invite_channel(
        &self,
        made_for: Option<uuid::Uuid>,
    ) -> anyhow::Result<Option<InviteChannel>> {
        let shown = |channel: &WireChannel| InviteChannel {
            id: channel.id,
            kind: channel.kind,
            name: channel.name.clone(),
        };
        let channels = self.guild_channels().await?;
        if let Some(id) = made_for {
            let id = self.ids().channel(ChannelId(id)).await?;
            if let Some(found) = channels.iter().find(|channel| channel.id == id) {
                return Ok(Some(shown(found)));
            }
        }
        Ok(channels
            .iter()
            .find(|channel| channel.kind != CATEGORY)
            .map(shown))
    }
}
