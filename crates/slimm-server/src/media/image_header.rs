// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reads an uploaded image's pixel size and whether it animates from its
//! header, without decoding it, so a picture that would be wrong for its
//! purpose is refused at upload rather than drawn by every client.
//!
//! The size check matters on its own: a few hundred bytes of PNG can declare
//! a 30000x30000 canvas, which passes any byte cap and then asks every viewer
//! to allocate gigabytes to draw it.

use std::io::{self, BufReader, Read};

use super::blob_store::BlobRef;
use super::content_type::{is_inline, sniff_content_type};

/// No uploaded picture may hold more pixels than this, whatever its purpose.
pub const MAX_IMAGE_PIXELS: u64 = 40_000_000;

/// Longest side of an avatar, Space icon or banner. Clients shrink to well
/// under this before uploading; it bounds what a hand-made request can send.
pub const MAX_PROFILE_IMAGE_SIDE: u32 = 4096;

/// Longest side of a custom emoji, which is never drawn larger than a line of text.
pub const MAX_EMOJI_SIDE: u32 = 1024;

/// What the header says about an image.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ImageHeader {
    pub content_type: &'static str,
    pub width: u32,
    pub height: u32,
    pub animated: bool,
}

/// Whether a purpose accepts a moving picture.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Motion {
    StillOnly,
    AnimatedAllowed,
}

/// Why a picture was refused.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ImageProblem {
    /// Not one of the inline picture types, or a header that does not parse.
    Unsupported,
    /// Moves, where only a still picture belongs.
    Animated,
    /// Wider, taller or larger in pixels than the purpose allows.
    TooLarge,
}

/// Checks `bytes` is a picture fit for a purpose that allows `motion` and
/// sides up to `max_side`.
pub fn check_image(
    bytes: &[u8],
    motion: Motion,
    max_side: u32,
) -> Result<ImageHeader, ImageProblem> {
    let header = inspect(bytes).ok_or(ImageProblem::Unsupported)?;
    if header.width == 0 || header.height == 0 {
        return Err(ImageProblem::Unsupported);
    }
    let pixels = u64::from(header.width) * u64::from(header.height);
    if header.width > max_side || header.height > max_side || pixels > MAX_IMAGE_PIXELS {
        return Err(ImageProblem::TooLarge);
    }
    if header.animated && motion == Motion::StillOnly {
        return Err(ImageProblem::Animated);
    }
    Ok(header)
}

/// The header of an inline picture type, or `None` for anything else or a
/// header too short or malformed to read.
pub fn inspect(bytes: &[u8]) -> Option<ImageHeader> {
    let content_type = sniff_content_type(bytes).filter(|ct| is_inline(ct))?;
    let (width, height, animated) = match content_type {
        "image/png" => png(bytes)?,
        "image/jpeg" => jpeg(bytes)?,
        "image/gif" => gif(bytes)?,
        "image/webp" => webp(bytes)?,
        _ => return None,
    };
    Some(ImageHeader {
        content_type,
        width,
        height,
        animated,
    })
}

fn be16(b: &[u8], at: usize) -> Option<u32> {
    Some(u32::from(u16::from_be_bytes(
        b.get(at..at + 2)?.try_into().ok()?,
    )))
}

fn le16(b: &[u8], at: usize) -> Option<u32> {
    Some(u32::from(u16::from_le_bytes(
        b.get(at..at + 2)?.try_into().ok()?,
    )))
}

fn be32(b: &[u8], at: usize) -> Option<u32> {
    Some(u32::from_be_bytes(b.get(at..at + 4)?.try_into().ok()?))
}

fn le24(b: &[u8], at: usize) -> Option<u32> {
    let s = b.get(at..at + 3)?;
    Some(u32::from(s[0]) | u32::from(s[1]) << 8 | u32::from(s[2]) << 16)
}

/// IHDR is always the first chunk; an `acTL` chunk before the image data is
/// what makes a PNG an APNG.
fn png(b: &[u8]) -> Option<(u32, u32, bool)> {
    if b.get(12..16)? != b"IHDR" {
        return None;
    }
    let (width, height) = (be32(b, 16)?, be32(b, 20)?);
    let mut at = 8;
    loop {
        let len = usize::try_from(be32(b, at)?).ok()?;
        match b.get(at + 4..at + 8)? {
            b"acTL" => return Some((width, height, true)),
            b"IDAT" | b"IEND" => return Some((width, height, false)),
            _ => at = at.checked_add(12)?.checked_add(len)?,
        }
    }
}

/// Whether a PNG says its colours are not the usual ones: a profile or a colour space of its own,
/// or a brightness curve or primaries that no `sRGB` chunk overrides.
pub(super) fn png_has_own_colours(b: &[u8]) -> bool {
    let (mut at, mut is_described, mut is_usual) = (8, false, false);
    while let (Some(len), Some(kind)) = (be32(b, at), b.get(at + 4..at + 8)) {
        match kind {
            b"iCCP" | b"cICP" => return true,
            b"gAMA" | b"cHRM" => is_described = true,
            b"sRGB" => is_usual = true,
            b"IDAT" | b"IEND" => break,
            _ => {}
        }
        at += 12 + len as usize;
    }
    is_described && !is_usual
}

/// The frame size is in the first start-of-frame segment; scanning stops at
/// start-of-scan, which no well-formed JPEG reaches before one.
fn jpeg(b: &[u8]) -> Option<(u32, u32, bool)> {
    jpeg_frame(b).map(|(_, width, height, _)| (width, height, false))
}

/// The marker, width, height and offset of a JPEG's first start-of-frame segment.
fn jpeg_frame(b: &[u8]) -> Option<(u8, u32, u32, usize)> {
    let mut at = 2;
    loop {
        while *b.get(at)? == 0xFF && *b.get(at + 1)? == 0xFF {
            at += 1;
        }
        if *b.get(at)? != 0xFF {
            return None;
        }
        let marker = *b.get(at + 1)?;
        if marker == 0x01 || (0xD0..=0xD8).contains(&marker) {
            at += 2;
            continue;
        }
        if marker == 0xD9 || marker == 0xDA {
            return None;
        }
        let len = usize::try_from(be16(b, at + 2)?).ok()?;
        let is_frame = (0xC0..=0xCF).contains(&marker) && !matches!(marker, 0xC4 | 0xC8 | 0xCC);
        if is_frame {
            return Some((marker, be16(b, at + 7)?, be16(b, at + 5)?, at));
        }
        at = at.checked_add(2)?.checked_add(len)?;
    }
}

/// Whether a JPEG codes its coefficients in several scans, which a decoder must hold whole.
pub fn jpeg_is_progressive(bytes: &[u8]) -> bool {
    matches!(
        jpeg_frame(bytes),
        Some((0xC2 | 0xC6 | 0xCA | 0xCE, _, _, _))
    )
}

/// Bytes per pixel of the whole-frame coefficient buffer a decoder keeps for a progressive JPEG
/// (two bytes a sample, rounded up); 0 for a JPEG that is not progressive.
pub fn jpeg_coefficient_bytes_per_pixel(bytes: &[u8]) -> u64 {
    let Some((0xC2 | 0xC6 | 0xCA | 0xCE, _, _, at)) = jpeg_frame(bytes) else {
        return 0;
    };
    let sampling = jpeg_sampling(bytes, at);
    let max_h = sampling.iter().map(|s| s.0).max().unwrap_or(1);
    let max_v = sampling.iter().map(|s| s.1).max().unwrap_or(1);
    let samples: u64 = sampling.iter().map(|s| s.0 * s.1).sum();
    (2 * samples).div_ceil(max_h * max_v)
}

/// The sampling factors, across and down, of each component of the frame that begins at `at`.
fn jpeg_sampling(bytes: &[u8], at: usize) -> Vec<(u64, u64)> {
    let count = bytes.get(at + 9).copied().map_or(0, usize::from);
    (0..count)
        .filter_map(|i| bytes.get(at + 11 + 3 * i).copied())
        .map(|hv| (u64::from(hv >> 4).max(1), u64::from(hv & 15).max(1)))
        .collect()
}

/// How many pixels share one colour in a JPEG, across and down: 2 and 2 where both are halved.
pub fn jpeg_chroma(bytes: &[u8]) -> (u8, u8) {
    let Some((_, _, _, at)) = jpeg_frame(bytes) else {
        return (1, 1);
    };
    let sampling = jpeg_sampling(bytes, at);
    let [light, colours @ ..] = &sampling[..] else {
        return (1, 1);
    };
    // The finer of the two colours decides.
    let across = colours.iter().map(|it| it.0).max().unwrap_or(light.0);
    let down = colours.iter().map(|it| it.1).max().unwrap_or(light.1);
    let shared = |light: u64, colour: u64| u8::try_from(light / colour).unwrap_or(1).max(1);
    (shared(light.0, across), shared(light.1, down))
}

/// The canvas of a GIF whose later blocks lie past what was read. It is reported as animated,
/// since only a still of its first frame is wanted from it.
pub fn gif_canvas(bytes: &[u8]) -> Option<ImageHeader> {
    (sniff_content_type(bytes) == Some("image/gif")).then_some(())?;
    Some(ImageHeader {
        content_type: "image/gif",
        width: le16(bytes, 6)?,
        height: le16(bytes, 8)?,
        animated: true,
    })
}

/// A GIF animates when it holds more than one image; counting them means
/// walking every block, since a frame count is stored nowhere.
fn gif(b: &[u8]) -> Option<(u32, u32, bool)> {
    walk_gif(&mut &b[..])
}

/// [`gif`] over a GIF read from its first byte. Every frame must lie inside the logical
/// screen, since some decoders grow the canvas to fit one that does not, past any cap on it.
/// Running out of bytes between blocks after a frame ends the walk as the trailer does, since
/// many encoders leave the trailer off.
fn walk_gif(r: &mut impl Read) -> Option<(u32, u32, bool)> {
    let mut screen = [0u8; 13];
    r.read_exact(&mut screen).ok()?;
    if &screen[..4] != b"GIF8" {
        return None;
    }
    let (width, height) = (le16(&screen, 6)?, le16(&screen, 8)?);
    skip_colour_table(r, screen[10])?;
    let mut frames = 0u32;
    loop {
        let mut introducer = [0u8; 1];
        if r.read(&mut introducer).ok()? == 0 {
            return (frames > 0).then_some((width, height, frames > 1));
        }
        match introducer[0] {
            0x3B => return Some((width, height, frames > 1)),
            0x21 => {
                skip(r, 1)?;
                skip_sub_blocks(r)?;
            }
            0x2C => {
                let mut frame = [0u8; 9];
                r.read_exact(&mut frame).ok()?;
                let right = le16(&frame, 0)? + le16(&frame, 4)?;
                let bottom = le16(&frame, 2)? + le16(&frame, 6)?;
                if right > width || bottom > height {
                    return None;
                }
                frames += 1;
                skip_colour_table(r, frame[8])?;
                skip(r, 1)?;
                skip_sub_blocks(r)?;
            }
            _ => return None,
        }
    }
}

/// The header of the GIF at `path`, walked to its last block so no frame past its canvas hides
/// beyond what a probe reads; `None` for anything else.
pub async fn gif_file(blob: &BlobRef) -> Option<ImageHeader> {
    let blob = blob.clone();
    let walked =
        crate::blocking::blocking(move || walk_gif(&mut BufReader::new(blob.open_sync().ok()?)))
            .await
            .ok()??;
    let (width, height, animated) = walked;
    Some(ImageHeader {
        content_type: "image/gif",
        width,
        height,
        animated,
    })
}

/// Skips the colour table a GIF's packed `flags` byte announces, if any.
fn skip_colour_table(r: &mut impl Read, flags: u8) -> Option<()> {
    if flags & 0x80 == 0 {
        return Some(());
    }
    skip(r, 3 << ((flags & 0x07) + 1))
}

fn skip_sub_blocks(r: &mut impl Read) -> Option<()> {
    loop {
        let mut len = [0u8; 1];
        r.read_exact(&mut len).ok()?;
        if len[0] == 0 {
            return Some(());
        }
        skip(r, u64::from(len[0]))?;
    }
}

fn skip(r: &mut impl Read, len: u64) -> Option<()> {
    (io::copy(&mut r.by_ref().take(len), &mut io::sink()).ok()? == len).then_some(())
}

/// The first chunk names the format: VP8X (extended, which carries the
/// animation flag), VP8 (lossy) or VP8L (lossless).
fn webp(b: &[u8]) -> Option<(u32, u32, bool)> {
    match b.get(12..16)? {
        b"VP8X" => {
            let animated = *b.get(20)? & 0x02 != 0;
            Some((le24(b, 24)? + 1, le24(b, 27)? + 1, animated))
        }
        b"VP8 " => {
            if b.get(23..26)? != [0x9D, 0x01, 0x2A] {
                return None;
            }
            Some((le16(b, 26)? & 0x3FFF, le16(b, 28)? & 0x3FFF, false))
        }
        b"VP8L" => {
            if *b.get(20)? != 0x2F {
                return None;
            }
            let bits = u32::from_le_bytes(b.get(21..25)?.try_into().ok()?);
            Some(((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1, false))
        }
        _ => None,
    }
}

#[cfg(test)]
mod tests;
