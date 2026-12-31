// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Making a picture that is already here smaller, for a copied server and for the pass over
//! stored files. See docs/decisions/0180-original-or-optimized-files.md.

use super::{
    Candidate, Compressed, DEFAULT_SETTINGS, Kind, Metadata, Policy, decode, inspect, jpeg_segments,
};

/// How far a decoded result may be off the computed size, because a JPEG is scaled in two steps.
const ROUNDING: u32 = 2;

/// The format of a stored file that can get smaller; HEIC and AVIF would grow, so they stay.
pub fn shrinkable_kind(prefix: &[u8]) -> Option<Kind> {
    Kind::sniff(prefix).filter(|kind| !matches!(kind, Kind::Heic | Kind::Avif))
}

/// At least a tenth smaller and otherwise the same picture, or `None` to leave the file alone.
pub fn shrink(candidate: Candidate, bytes: &[u8], metadata: Metadata) -> Option<Compressed> {
    if candidate.kind == Kind::Jpeg && !jpeg_segments::is_complete(bytes) {
        return None;
    }
    let policy = Policy {
        extensions: Vec::new(),
        metadata,
    };
    let made = match candidate.kind {
        Kind::Heic | Kind::Avif => None,
        Kind::Jpeg => super::recompress_photo(candidate, bytes, &policy, &DEFAULT_SETTINGS),
        _ => super::convert(candidate, bytes, &policy, &DEFAULT_SETTINGS),
    };
    made.filter(|made| super::saves_enough(made.bytes.len(), bytes.len()))
}

/// Whether `made` decodes to its last row and is as large as shrinking `source` should leave it.
pub fn is_whole(source: Candidate, made: &[u8]) -> bool {
    let decoded = Kind::sniff(made)
        .filter(|kind| *kind != Kind::Jpeg || jpeg_segments::is_complete(made))
        .and_then(|kind| inspect(kind, made))
        .and_then(|it| Some((it.kind, decode::decode(it, made, u32::MAX)?)));
    let Some((kind, decoded)) = decoded else {
        return false;
    };
    let (w, h) = expected_size(source, kind);
    let found = (decoded.image.width(), decoded.image.height());
    let near = |a: u32, b: u32| a.abs_diff(b) <= ROUNDING;
    // A photo that was stored lying on its side comes out upright.
    (near(found.0, w) && near(found.1, h)) || (near(found.0, h) && near(found.1, w))
}

/// Only what becomes a JPEG is ever scaled.
fn expected_size(source: Candidate, made: Kind) -> (u32, u32) {
    let (w, h) = (source.width, source.height);
    let (edge, cap) = (w.max(h), DEFAULT_SETTINGS.for_picture(&source).long_edge);
    if edge <= cap || made != Kind::Jpeg {
        return (w, h);
    }
    let scaled = |side: u32| (u64::from(side) * u64::from(cap) / u64::from(edge)).max(1) as u32;
    (scaled(w), scaled(h))
}
