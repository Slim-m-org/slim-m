// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Roles. A role's colour is one of ten here, so it is shown as that colour's value.

use slimm_discord::permissions;
use slimm_discord::role::{Role as WireRole, RoleColors, RoleTags};

use super::View;
use crate::store::{ROLE_COLOR_COUNT, Role};

/// The client's role palette, in the order the stored numbers name it.
const PALETTE: [i64; ROLE_COLOR_COUNT] = [
    0xC9_A2_27, 0x58_B4_D8, 0x7A_8F_A6, 0x8A_6F_A8, 0x6F_A8_8A, 0xA8_7A_6F, 0xC7_5B_5B, 0xD0_8A_3E,
    0xC4_6F_A0, 0x4F_A3_A0,
];

impl View {
    pub(crate) async fn role(&self, role: &Role) -> anyhow::Result<WireRole> {
        let index = role.color.and_then(|index| usize::try_from(index).ok());
        let color = index
            .and_then(|index| PALETTE.get(index))
            .copied()
            .unwrap_or(0);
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
            permissions: permissions::to_discord(role.permissions.bits()).to_string(),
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
