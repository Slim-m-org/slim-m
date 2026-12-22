// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The colours a rendered board uses: the app's light theme and its pen palette.

/// An opaque sRGB colour.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Rgb(pub u8, pub u8, pub u8);

/// The board's background, `surfaceBase` in the light theme.
pub const BACKGROUND: Rgb = Rgb(0xF7, 0xF8, 0xF9);
/// The frame around the shared board, `borderSubtle`.
pub const BOARD_FRAME: Rgb = Rgb(0xDC, 0xE0, 0xE5);
/// Default text ink, `textPrimary`.
pub const TEXT_INK: Rgb = Rgb(0x1B, 0x1E, 0x22);
/// What an automatic note ink falls back on when the default cannot be read: the dark and light themes' text.
const DARK_INK: Rgb = TEXT_INK;
const LIGHT_INK: Rgb = Rgb(0xEC, 0xED, 0xEF);
/// An edge's own colour when it names none, `textSecondary`.
pub const EDGE_INK: Rgb = Rgb(0x5B, 0x61, 0x69);
/// The chip behind an edge label, `surfaceRaised`.
pub const LABEL_FILL: Rgb = Rgb(0xFF, 0xFF, 0xFF);
/// A placeholder box's fill and outline (`stripe` over the board, `textDisabled`).
pub const PLACEHOLDER_FILL: Rgb = Rgb(0xE9, 0xEA, 0xEC);
pub const PLACEHOLDER_LINE: Rgb = Rgb(0x8A, 0x92, 0x9B);

pub const NOTE: Rgb = Rgb(0xE8, 0xB0, 0x4B);
pub const SHAPE: Rgb = Rgb(0x5B, 0x8F, 0xD6);
pub const ANNOTATION: Rgb = Rgb(0xE8, 0x6A, 0x5C);

/// The opacity a note without `fill_opacity` has always had.
pub const NOTE_TINT: f32 = 0.18;

/// The fill a frame without `fill_opacity` shows, as in the app.
pub const FRAME_TINT: f32 = 0.06;

/// Minimum contrast an automatic note ink keeps against what is behind it.
const MIN_CONTRAST: f32 = 4.5;

const PEN_KEYS: [(&str, Rgb); 6] = [
    ("annotation", ANNOTATION),
    ("amber", NOTE),
    ("green", Rgb(0x6F, 0xBF, 0x73)),
    ("blue", SHAPE),
    ("purple", Rgb(0x8C, 0x6F, 0xE0)),
    ("pink", Rgb(0xE0, 0x69, 0x9A)),
];

impl Rgb {
    /// `#rrggbb`, lower case.
    pub fn hex(self) -> String {
        format!("#{:02x}{:02x}{:02x}", self.0, self.1, self.2)
    }

    fn parse_hex(text: &str) -> Option<Self> {
        let digits = text.strip_prefix('#')?;
        if digits.len() != 6 || !digits.bytes().all(|b| b.is_ascii_hexdigit()) {
            return None;
        }
        let channel = |at: usize| u8::from_str_radix(&digits[at..at + 2], 16).ok();
        Some(Self(channel(0)?, channel(2)?, channel(4)?))
    }

    fn luminance(self) -> f32 {
        let linear = |c: u8| {
            let c = f32::from(c) / 255.0;
            if c <= 0.039_28 {
                c / 12.92
            } else {
                ((c + 0.055) / 1.055).powf(2.4)
            }
        };
        0.2126 * linear(self.0) + 0.7152 * linear(self.1) + 0.0722 * linear(self.2)
    }

    /// `self` at `alpha` over `behind`.
    pub fn over(self, alpha: f32, behind: Self) -> Self {
        let mix =
            |a: u8, b: u8| (f32::from(a) * alpha + f32::from(b) * (1.0 - alpha)).round() as u8;
        Self(
            mix(self.0, behind.0),
            mix(self.1, behind.1),
            mix(self.2, behind.2),
        )
    }
}

/// A pen palette key or `#rrggbb`, else `fallback`.
pub fn resolve(key: Option<&str>, fallback: Rgb) -> Rgb {
    let Some(key) = key else { return fallback };
    PEN_KEYS
        .iter()
        .find(|(name, _)| *name == key)
        .map(|(_, colour)| *colour)
        .or_else(|| Rgb::parse_hex(key))
        .unwrap_or(fallback)
}

fn contrast(a: Rgb, b: Rgb) -> f32 {
    let (a, b) = (a.luminance(), b.luminance());
    (a.max(b) + 0.05) / (a.min(b) + 0.05)
}

fn better_on(behind: Rgb, a: Rgb, b: Rgb) -> Rgb {
    if contrast(a, behind) >= contrast(b, behind) {
        a
    } else {
        b
    }
}

/// A note's text colour: the one it names, else the first of the theme ink, the flipped ink and black or white that reads on its fill.
pub fn note_ink(named: Option<&str>, fill: Rgb, opacity: f32) -> Rgb {
    if let Some(named) = named.filter(|n| *n != "auto") {
        return resolve(Some(named), TEXT_INK);
    }
    let behind = fill.over(opacity, BACKGROUND);
    if contrast(TEXT_INK, behind) >= MIN_CONTRAST {
        return TEXT_INK;
    }
    let flipped = better_on(behind, DARK_INK, LIGHT_INK);
    if contrast(flipped, behind) >= MIN_CONTRAST {
        return flipped;
    }
    better_on(behind, Rgb(0, 0, 0), Rgb(255, 255, 255))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_key_a_hex_and_a_stranger_resolve() {
        assert_eq!(resolve(Some("green"), NOTE), Rgb(0x6F, 0xBF, 0x73));
        assert_eq!(resolve(Some("#102030"), NOTE), Rgb(0x10, 0x20, 0x30));
        assert_eq!(resolve(Some("#12"), NOTE), NOTE);
        assert_eq!(resolve(None, SHAPE), SHAPE);
    }

    #[test]
    fn automatic_ink_flips_on_a_solid_dark_fill() {
        let ink = note_ink(None, Rgb(0x10, 0x10, 0x20), 1.0);
        assert_eq!(ink, LIGHT_INK);
        assert_eq!(note_ink(None, NOTE, NOTE_TINT), TEXT_INK);
        assert_eq!(note_ink(Some("#ff0000"), NOTE, 1.0), Rgb(255, 0, 0));
    }
}
