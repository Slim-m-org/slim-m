// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Roles.

use slimm_discord::role::{Role as WireRole, RoleColors, RoleTags};

use super::View;
use crate::store::{ROLE_PALETTE, Role};

/// What a bot sees and may send back. Zero is no colour there, so black goes one up.
fn color_for_bots(role: &Role) -> i64 {
    let index = role.color.and_then(|index| usize::try_from(index).ok());
    let of_palette = index.and_then(|index| ROLE_PALETTE.get(index).copied());
    match role.color_rgb {
        Some(exact) => exact.max(1),
        None => of_palette.unwrap_or(0),
    }
}

impl View {
    pub(crate) async fn role(&self, role: &Role) -> anyhow::Result<WireRole> {
        let color = color_for_bots(role);
        let tags = match role.managed_bot_id {
            Some(bot) => Some(RoleTags {
                bot_id: Some(self.ids().user(bot).await?),
            }),
            None => None,
        };
        let name = if role.is_everyone {
            "@everyone"
        } else {
            &role.name
        };
        Ok(WireRole {
            id: self.ids().role(role.id).await?,
            name: name.to_owned(),
            color,
            colors: RoleColors {
                primary_color: color,
                ..RoleColors::default()
            },
            hoist: role.hoist,
            position: role.position,
            permissions: self.role_bits(role).await?.to_string(),
            managed: role.managed_bot_id.is_some() || role.is_bots_role,
            mentionable: role.mentionable,
            tags,
            ..WireRole::default()
        })
    }

    pub(crate) async fn all_roles(&self) -> anyhow::Result<Vec<WireRole>> {
        let mut roles = Vec::new();
        for role in self.roles().await? {
            roles.push(self.role(role).await?);
        }
        Ok(roles)
    }
}
