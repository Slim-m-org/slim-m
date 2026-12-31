// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a PNG says beside its pixels that a JPEG could not say as well.

/// Chunks a JPEG needs no counterpart for, or gets one.
const PLAIN: [&[u8; 4]; 17] = [
    b"IHDR", b"PLTE", b"IDAT", b"IEND", b"tRNS", b"cHRM", b"gAMA", b"iCCP", b"sBIT", b"sRGB",
    b"bKGD", b"hIST", b"pHYs", b"sPLT", b"tIME", b"eXIf", b"cICP",
];
const SRGB_GAMMA: u32 = 45455;
/// White, red, green and blue, as `cHRM` writes them.
const SRGB_COLOURS: [u32; 8] = [31270, 32900, 64000, 33000, 30000, 60000, 15000, 6000];
/// How far a rounded value may be off.
const NEAR: u32 = 200;
/// `cICP` of sRGB, and of the same colours with the curve of video.
const SRGB_CODES: [&[u8]; 2] = [&[1, 13, 0, 1], &[1, 1, 0, 1]];

/// What was found while walking the chunks.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub(super) struct Says {
    /// Its colours mean something else than plain numbers do, and no profile says so.
    pub(super) has_own_colours: bool,
    /// Text or what a program keeps for itself, such as a drawing that can still be edited.
    pub(super) has_more: bool,
    /// Bytes after its end.
    pub(super) has_tail: bool,
}

pub(super) fn read(png: &[u8]) -> Says {
    let mut says = Says::default();
    let (mut has_profile, mut is_other, mut is_coded) = (false, false, false);
    let mut at = 8;
    while let Some(header) = png.get(at..at + 8) {
        let (len, name) = header.split_at(4);
        let len = u32::from_be_bytes([len[0], len[1], len[2], len[3]]) as usize;
        let data = png
            .get(at + 8..(at + 8).saturating_add(len))
            .unwrap_or_default();
        match name {
            b"iCCP" | b"sRGB" => has_profile = true,
            b"cICP" => is_coded = !SRGB_CODES.contains(&data),
            b"gAMA" => is_other |= !is_near(data, &[SRGB_GAMMA]),
            b"cHRM" => is_other |= !is_near(data, &SRGB_COLOURS),
            _ => says.has_more |= !PLAIN.iter().any(|plain| *plain == name),
        }
        at = at.saturating_add(12).saturating_add(len);
        if name == b"IEND" {
            says.has_tail = at < png.len();
            break;
        }
    }
    // `cICP` counts for more than a profile, and a profile for more than the older two.
    says.has_own_colours = is_coded || (is_other && !has_profile);
    says
}

fn is_near(data: &[u8], wanted: &[u32]) -> bool {
    let values = data
        .as_chunks::<4>()
        .0
        .iter()
        .map(|it| u32::from_be_bytes(*it));
    data.len() == wanted.len() * 4
        && values
            .zip(wanted)
            .all(|(found, wanted)| found.abs_diff(*wanted) <= NEAR)
}
