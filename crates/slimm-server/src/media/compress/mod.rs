// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Visually lossless photo compression for uploads, an admin choice.
//!
//! A photograph becomes a smaller upright JPEG that every client draws; a
//! screenshot or drawing stays pixel-identical and only gets smaller bytes;
//! anything that moves, or that no decoder here handles, is left alone. The
//! caller stores the result only when [`compress`] returns one.

use image::ImageDecoder;

use super::image_header;

mod classify;
mod container_strip;
mod cost;
mod decode;
mod exif;
mod heic_strip;
mod jpeg_out;
mod jpeg_segments;
mod png_chunks;
mod png_opt;
mod shrink;
mod sniff;
#[cfg(test)]
mod tests;
#[cfg(test)]
mod tests_colour;
#[cfg(test)]
mod tests_memory;
#[cfg(test)]
mod tests_shrink;
#[cfg(test)]
mod tests_tiff;

pub use container_strip::strip as strip_metadata;
pub use cost::peak_bytes;
pub use jpeg_encoder::SamplingFactor;
pub use jpeg_out::{DEFAULT as DEFAULT_SETTINGS, Settings, TableKind};
pub use shrink::{is_whole, shrink, shrinkable_kind};
pub use sniff::Kind;

/// The extensions a new deployment lists: photo formats that clients draw or cannot draw at all.
pub const DEFAULT_EXTENSIONS: &[&str] =
    &["jpg", "jpeg", "heic", "heif", "png", "webp", "bmp", "tiff"];

/// Largest file worth reading into memory to look at.
pub const MAX_SOURCE_BYTES: u64 = 256 * 1024 * 1024;
/// Largest picture, in pixels, this module decodes; a bigger one is stored as sent.
pub const MAX_SOURCE_PIXELS: u64 = 160_000_000;
/// A re-encode must save at least this share of the bytes to replace a file that already displays.
const MIN_SAVING_PERCENT: usize = 10;

/// Why an extension list was refused.
#[derive(Debug, PartialEq, Eq)]
pub enum ExtensionError {
    /// Not a plain extension: empty, too long or not letters and digits.
    Malformed(String),
    /// Well formed, but no format this module converts uses it.
    Unsupported(String),
    TooMany,
}

/// Most extensions an admin may list.
const MAX_EXTENSIONS: usize = 24;

const ALL_KINDS: [Kind; 6] = [
    Kind::Jpeg,
    Kind::Png,
    Kind::Webp,
    Kind::Heic,
    Kind::Bmp,
    Kind::Tiff,
];

/// Every extension some supported format answers to.
pub fn supported_extensions() -> Vec<&'static str> {
    ALL_KINDS
        .iter()
        .flat_map(|k| k.extensions().iter().copied())
        .collect()
}

/// Lowercases, drops a leading dot or `*.`, removes duplicates and refuses
/// anything that is not an extension of a supported format.
pub fn normalize_extensions(raw: &[String]) -> Result<Vec<String>, ExtensionError> {
    let supported = supported_extensions();
    let mut out: Vec<String> = Vec::new();
    for entry in raw {
        let ext = entry
            .trim()
            .trim_start_matches("*.")
            .trim_start_matches('.')
            .to_ascii_lowercase();
        if ext.is_empty() || ext.len() > 8 || !ext.bytes().all(|b| b.is_ascii_alphanumeric()) {
            return Err(ExtensionError::Malformed(entry.clone()));
        }
        if !supported.contains(&ext.as_str()) {
            return Err(ExtensionError::Unsupported(ext));
        }
        if !out.contains(&ext) {
            out.push(ext);
        }
    }
    if out.len() > MAX_EXTENSIONS {
        return Err(ExtensionError::TooMany);
    }
    Ok(out)
}

/// What happens to the metadata a photo carries.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Metadata {
    Keep,
    RemoveLocation,
    RemoveAll,
}

impl Metadata {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Keep => "keep",
            Self::RemoveLocation => "remove_location",
            Self::RemoveAll => "remove_all",
        }
    }

    pub fn parse(value: &str) -> Option<Self> {
        match value {
            "keep" => Some(Self::Keep),
            "remove_location" => Some(Self::RemoveLocation),
            "remove_all" => Some(Self::RemoveAll),
            _ => None,
        }
    }
}

/// An admin's choices for what to compress and how.
#[derive(Debug, Clone)]
pub struct Policy {
    /// Lowercase extensions, without the dot, that make a sniffed format eligible.
    pub extensions: Vec<String>,
    pub metadata: Metadata,
}

/// The file to store in place of the upload.
#[derive(Debug)]
pub struct Compressed {
    pub bytes: Vec<u8>,
    pub content_type: &'static str,
    pub extension: &'static str,
}

pub use decode::jpeg_scale_divisor;

/// A JPEG of `width` by `height` decoded at a reduced DCT scale that keeps its long side at least
/// `long_edge`, with the EXIF orientation still to apply.
pub fn decode_reduced_jpeg(
    bytes: &[u8],
    width: u32,
    height: u32,
    long_edge: u32,
) -> Option<(image::DynamicImage, u16)> {
    let candidate = Candidate {
        kind: Kind::Jpeg,
        width,
        height,
        ..Candidate::default()
    };
    let decoded = decode::decode(candidate, bytes, long_edge)?;
    Some((decoded.image, decoded.orientation))
}

/// A file worth decoding: the format, and how many pixels that costs.
#[derive(Debug, Clone, Copy, Default)]
pub struct Candidate {
    pub kind: Kind,
    pub width: u32,
    pub height: u32,
    /// What a progressive JPEG's whole-frame coefficients cost per pixel; 0 for any other file.
    pub coefficient_bytes_per_pixel: u64,
    /// What a pixel takes once decoded; 0 for a HEIC, whose decoder has a rate of its own.
    pub decoded_bytes_per_pixel: u64,
    /// What a pixel takes in the file before that is packed; it only counts for a PNG.
    pub raw_bits_per_pixel: u64,
    /// How many pixels share a colour across and down, in a JPEG.
    pub chroma: (u8, u8),
}

impl Candidate {
    pub fn pixels(&self) -> u64 {
        u64::from(self.width) * u64::from(self.height)
    }
}

/// Whether `prefix` (the file's first bytes) is a format the policy lists.
pub fn eligible_kind(prefix: &[u8], policy: &Policy) -> Option<Kind> {
    let kind = Kind::sniff(prefix)?;
    kind.extensions()
        .iter()
        .any(|ext| policy.extensions.iter().any(|listed| listed == ext))
        .then_some(kind)
}

/// Checks a whole file is a still picture of a size this module will handle.
pub fn inspect(kind: Kind, bytes: &[u8]) -> Option<Candidate> {
    if sniff::is_animated_or_multipage(kind, bytes) {
        return None;
    }
    let mut found = header(kind, bytes)?;
    if kind == Kind::Jpeg {
        found.coefficient_bytes_per_pixel = image_header::jpeg_coefficient_bytes_per_pixel(bytes);
        found.chroma = image_header::jpeg_chroma(bytes);
    }
    (1..=MAX_SOURCE_PIXELS)
        .contains(&found.pixels())
        .then_some(found)
}

fn header(kind: Kind, bytes: &[u8]) -> Option<Candidate> {
    if kind == Kind::Heic {
        use zune_heic::HeifDecoder;
        use zune_heic::zune_core::bytestream::ZCursor;
        let mut decoder = HeifDecoder::new(ZCursor::new(bytes));
        decoder.decode_headers().ok()?;
        return Some(Candidate {
            kind,
            width: decoder.width()? as u32,
            height: decoder.height()? as u32,
            ..Candidate::default()
        });
    }
    let reader = image::ImageReader::new(std::io::Cursor::new(bytes));
    let decoder = reader.with_guessed_format().ok()?.into_decoder().ok()?;
    let (width, height) = decoder.dimensions();
    Some(Candidate {
        kind,
        width,
        height,
        decoded_bytes_per_pixel: u64::from(decoder.color_type().bytes_per_pixel()),
        raw_bits_per_pixel: u64::from(decoder.original_color_type().bits_per_pixel()),
        ..Candidate::default()
    })
}

/// The smaller replacement for `bytes`, or `None` to store the upload as sent.
pub fn compress(
    candidate: Candidate,
    bytes: &[u8],
    policy: &Policy,
    settings: &Settings,
) -> Option<Compressed> {
    let kind = candidate.kind;
    let worth_storing = |result: &Compressed| {
        let is_lossless = kind == Kind::Png && result.content_type == kind.content_type();
        kind.needs_conversion()
            || saves_enough(result.bytes.len(), bytes.len())
            || (is_lossless && result.bytes.len() < bytes.len())
    };
    match kind {
        Kind::Jpeg => recompress_photo(candidate, bytes, policy, settings)
            .filter(worth_storing)
            .or_else(|| strip_jpeg(bytes, policy.metadata)),
        _ => convert(candidate, bytes, policy, settings).filter(worth_storing),
    }
}

fn saves_enough(made: usize, source: usize) -> bool {
    made * 100 <= source * (100 - MIN_SAVING_PERCENT)
}

/// The upload with the policy's metadata removed and nothing else changed, or `None` when it has none to remove.
pub fn strip_only(kind: Kind, bytes: &[u8], metadata: Metadata) -> Option<Compressed> {
    container_strip::strip(kind, bytes, metadata).map(|bytes| Compressed {
        bytes,
        content_type: kind.content_type(),
        extension: kind.extensions()[0],
    })
}

fn jpeg(bytes: Vec<u8>) -> Compressed {
    Compressed {
        bytes,
        content_type: "image/jpeg",
        extension: "jpg",
    }
}

fn png(bytes: Vec<u8>) -> Compressed {
    Compressed {
        bytes,
        content_type: "image/png",
        extension: "png",
    }
}

fn strip_jpeg(bytes: &[u8], metadata: Metadata) -> Option<Compressed> {
    jpeg_segments::strip(bytes, metadata).map(jpeg)
}

fn recompress_photo(
    candidate: Candidate,
    bytes: &[u8],
    policy: &Policy,
    settings: &Settings,
) -> Option<Compressed> {
    let settings = settings.for_picture(&candidate);
    let decoded = decode::decode(candidate, bytes, settings.long_edge)?;
    jpeg_out::encode(decoded, policy.metadata, &settings).map(jpeg)
}

fn convert(
    candidate: Candidate,
    bytes: &[u8],
    policy: &Policy,
    settings: &Settings,
) -> Option<Compressed> {
    let kind = candidate.kind;
    let pack = || png_opt::optimize(bytes, policy.metadata).map(png);
    if kind == Kind::Png {
        let says = png_chunks::read(bytes);
        let keeps = policy.metadata == Metadata::Keep;
        if keeps && says.has_tail {
            return None;
        }
        if says.has_own_colours || (keeps && says.has_more) {
            return pack();
        }
    }
    let settings = settings.for_picture(&candidate);
    let decoded = decode::decode(candidate, bytes, settings.long_edge)?;
    let is_drawn = decoded.has_transparency() || classify::is_graphic(&decoded.image);
    match (kind, is_drawn) {
        (Kind::Png, true) => {
            // The packer unpacks the file once more, so both would be held at once.
            drop(decoded);
            pack()
        }
        (Kind::Webp, true) => None,
        (_, true) => {
            let mut upright = decoded.image;
            decode::apply_orientation(&mut upright, decoded.orientation);
            png_opt::encode(upright, decoded.icc.as_deref(), policy.metadata).map(png)
        }
        (Kind::Webp, false) if !needs_shrink(&decoded, &settings) => None,
        (_, false) => jpeg_out::encode(decoded, policy.metadata, &settings).map(jpeg),
    }
}

fn needs_shrink(decoded: &decode::Decoded, settings: &Settings) -> bool {
    decoded.image.width().max(decoded.image.height()) > settings.long_edge
}
