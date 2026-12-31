// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What colour a role has: any colour, kept exactly, with the nearest of a small palette beside it
//! for apps that know only that (decision 0176).

/// How many colours the role palette holds; the client's palette is the same length.
pub const ROLE_COLOR_COUNT: usize = 11;

/// The client's role palette, in the order the stored numbers name it.
pub(crate) const ROLE_PALETTE: [i64; ROLE_COLOR_COUNT] = [
    0xC9_A2_27, 0x58_B4_D8, 0x7A_8F_A6, 0x8A_6F_A8, 0x6F_A8_8A, 0xA8_7A_6F, 0xC7_5B_5B, 0xD0_8A_3E,
    0xC4_6F_A0, 0x4F_A3_A0, 0xA8_A8_A8,
];

/// The palette's last one. Names in it keep the colour of ordinary text.
pub(crate) const NEUTRAL_ROLE_COLOR: usize = ROLE_COLOR_COUNT - 1;

/// Parts that differ by less than this are seen as grey.
const GREY_BELOW: i64 = 24;
/// Nobody tells one colour from another below this.
const BLACK_BELOW: i64 = 0x30;

/// A role's colour as it is stored; the default is none.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct RoleColor {
    index: Option<i64>,
    rgb: Option<i64>,
}

impl RoleColor {
    /// One of the palette, for an index below [`ROLE_COLOR_COUNT`].
    pub fn of_palette(index: i64) -> Option<Self> {
        let is_known = usize::try_from(index).is_ok_and(|index| index < ROLE_COLOR_COUNT);
        is_known.then_some(Self {
            index: Some(index),
            rgb: None,
        })
    }

    /// Any colour as 0xRRGGBB; bits above those say nothing.
    pub fn exact(rgb: i64) -> Self {
        let rgb = rgb & 0xFF_FF_FF;
        Self {
            index: Some(nearest(rgb)),
            rgb: Some(rgb),
        }
    }

    pub fn index(self) -> Option<i64> {
        self.index
    }

    pub fn rgb(self) -> Option<i64> {
        self.rgb
    }
}

/// White, grey or black. The distance to a palette of colours says pink or brown for them.
fn is_neutral(rgb: i64) -> bool {
    let parts = [rgb >> 16 & 0xFF, rgb >> 8 & 0xFF, rgb & 0xFF];
    let most = parts.into_iter().max().unwrap_or(0);
    let least = parts.into_iter().min().unwrap_or(0);
    most < BLACK_BELOW || most - least < GREY_BELOW
}

/// The palette's number for the colour closest to this one.
fn nearest(rgb: i64) -> i64 {
    if is_neutral(rgb) {
        return NEUTRAL_ROLE_COLOR as i64;
    }
    let distance = |one: i64| {
        let part = |shift: i64| (one >> shift & 0xFF) - (rgb >> shift & 0xFF);
        let (red, green, blue) = (part(16), part(8), part(0));
        // The eye tells greens apart best and blues worst.
        2 * red * red + 4 * green * green + 3 * blue * blue
    };
    let nearest = (0..NEUTRAL_ROLE_COLOR).min_by_key(|&index| distance(ROLE_PALETTE[index]));
    nearest.unwrap_or(NEUTRAL_ROLE_COLOR) as i64
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_colour_becomes_the_closest_of_the_palette() {
        for (index, color) in ROLE_PALETTE.into_iter().enumerate() {
            assert_eq!(nearest(color), index as i64);
        }
        assert_eq!(ROLE_PALETTE[nearest(0xFF_00_00) as usize], 0xC7_5B_5B);
        assert_eq!(ROLE_PALETTE[nearest(0x1A_BC_9C) as usize], 0x4F_A3_A0);
    }

    #[test]
    fn white_grey_and_black_are_no_colour_of_the_palette() {
        for neutral in [
            0xFF_FF_FF, 0xFE_FE_FE, 0x95_A5_A6, 0x80_80_80, 0x01_01_01, 0x1F_00_00, 0,
        ] {
            assert_eq!(nearest(neutral), NEUTRAL_ROLE_COLOR as i64, "{neutral:x}");
        }
        for color in [0xFF_C0_CB, 0x7B_3F_00, 0x00_00_80, 0x60_7D_8B, 0xFF_FF_00] {
            assert_ne!(nearest(color), NEUTRAL_ROLE_COLOR as i64, "{color:x}");
        }
    }

    #[test]
    fn an_index_has_to_be_one_of_the_palette() {
        let last = NEUTRAL_ROLE_COLOR as i64;
        assert_eq!(RoleColor::of_palette(last).unwrap().index(), Some(last));
        assert!(RoleColor::of_palette(last + 1).is_none());
        assert!(RoleColor::of_palette(-1).is_none());
    }
}
