// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How much memory making one picture smaller can take, told from its header.

use super::{Candidate, Kind, Settings, decode};

const JPEG_BYTES_PER_PIXEL: u64 = 5;
const HEIC_BYTES_PER_PIXEL: u64 = 7;
const OTHER_BYTES_PER_PIXEL: u64 = 8;
const RESIZED_BYTES_PER_PIXEL: u64 = 4;
pub(super) const FIXED_BYTES: u64 = 24 * 1024 * 1024;
/// A plain copy with 8 bits per colour, which most steps make first.
const RGB_BYTES: u64 = 3;

/// The most memory compressing this file can hold at once, in bytes: the
/// source, the decoded pixels (reduced when a JPEG is decoded at a smaller
/// DCT scale), the resized pixels, a progressive JPEG's whole-frame coefficients
/// and a fixed allowance for codec state, or what the largest single step takes
/// where that is more.
/// Per-pixel factors come from measured peaks in docs/research/media-compression.md.
pub fn peak_bytes(candidate: Candidate, source_len: u64, settings: &Settings) -> u64 {
    let settings = settings.for_picture(&candidate);
    let (w, h) = (u64::from(candidate.width), u64::from(candidate.height));
    let (edge, cap) = (w.max(h), u64::from(settings.long_edge));
    let divisor = if candidate.kind == Kind::Jpeg {
        decode::jpeg_scale_divisor(candidate.width, candidate.height, settings.long_edge)
    } else {
        1
    };
    let decoded_px = (w / divisor).max(1) * (h / divisor).max(1);
    let is_resized = edge > cap;
    let out_px = if is_resized {
        (w * cap / edge).max(1) * (h * cap / edge).max(1)
    } else {
        decoded_px
    };
    // A picture that turns out to be drawn is packed at its full size.
    let kept_px = match candidate.kind {
        Kind::Jpeg | Kind::Heic | Kind::Webp => out_px,
        _ => decoded_px,
    };
    let per_decoded_pixel = match candidate.kind {
        Kind::Jpeg => JPEG_BYTES_PER_PIXEL,
        Kind::Heic => HEIC_BYTES_PER_PIXEL,
        _ => OTHER_BYTES_PER_PIXEL,
    };
    let usual = decoded_px * per_decoded_pixel + kept_px * RESIZED_BYTES_PER_PIXEL;
    let decoded = decoded_px * candidate.decoded_bytes_per_pixel;
    let as_rgb = decoded + decoded_px * RGB_BYTES;
    // Lanczos scales one way first and keeps that beside both pictures.
    let resizing = match is_resized {
        true => (2 * decoded_px + out_px) * RGB_BYTES,
        false => 0,
    };
    // The encoder first sorts the pixels by colour, which is a second copy of them.
    let encoding = out_px * (2 * RGB_BYTES + jpeg_coefficient_bytes(&settings) + 1);
    let largest = [
        usual,
        as_rgb,
        resizing,
        encoding,
        packing(&candidate, source_len),
    ];
    source_len
        + largest.into_iter().max().unwrap_or(usual)
        + candidate.pixels() * candidate.coefficient_bytes_per_pixel
        + FIXED_BYTES
}

/// The encoder holds two bytes for every sample of its result until that is written.
fn jpeg_coefficient_bytes(settings: &Settings) -> u64 {
    let factors = settings.sampling as u8;
    2 + 4_u64.div_ceil(u64::from((factors >> 4) & 7) * u64::from(factors & 15))
}

/// oxipng holds the unpacked file, one with fewer bytes per pixel, that one filtered and room for
/// it packed again, and copies of what it read and wrote.
fn packing(candidate: &Candidate, source_len: u64) -> u64 {
    let raw = match candidate.kind {
        Kind::Png => (candidate.pixels() * candidate.raw_bits_per_pixel).div_ceil(8),
        Kind::Bmp | Kind::Tiff => candidate.pixels() * (RGB_BYTES + 1),
        _ => return 0,
    };
    raw * 7 / 2 + 2 * source_len
}
