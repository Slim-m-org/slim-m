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

/// The palette's number for the colour closest to this one; `None` for Discord's "no colour".
pub(crate) fn nearest_color(rgb: i64) -> Option<usize> {
    let distance = |one: i64| {
        let part = |shift: i64| (one >> shift & 0xFF) - (rgb >> shift & 0xFF);
        let (red, green, blue) = (part(16), part(8), part(0));
        // The eye tells greens apart best and blues worst.
        2 * red * red + 4 * green * green + 3 * blue * blue
    };
    let mut palette = PALETTE.into_iter().enumerate();
    (rgb != 0)
        .then(|| palette.by_ref().min_by_key(|(_, one)| distance(*one)))
        .flatten()
        .map(|(index, _)| index)
}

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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_colour_becomes_the_closest_of_the_palette() {
        for (index, color) in PALETTE.into_iter().enumerate() {
            assert_eq!(nearest_color(color), Some(index));
        }
        let shown = |rgb| nearest_color(rgb).map(|index| PALETTE[index]);
        assert_eq!(shown(0xFF_00_00), Some(0xC7_5B_5B));
        assert_eq!(shown(0x1A_BC_9C), Some(0x4F_A3_A0));
        assert_eq!(shown(0), None);
    }
}
