// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Shrinking a photograph and writing it as a JPEG every client can draw.

use fast_image_resize::images::{TypedImage, TypedImageRef};
use fast_image_resize::pixels::{InnerPixel, U8, U8x3};
use fast_image_resize::{FilterType, PixelTrait, ResizeAlg, ResizeOptions, Resizer};
use image::{DynamicImage, GrayImage, RgbImage};
use jpeg_encoder::{
    Encoder, ImageBuffer, JpegColorType, QuantizationTableType, SamplingFactor, rgb_to_ycbcr,
};

use super::decode::{Decoded, apply_orientation};
use super::exif::{self, Rewrite};
use super::jpeg_segments::push_app1;
use super::sniff::Kind;
use super::{Candidate, Metadata};

/// How a photograph is written. The numbers come from the measurements in
/// `docs/research/media-compression.md`.
#[derive(Debug, Clone, Copy)]
pub struct Settings {
    pub quality: u8,
    /// For a picture from a lossless file that has so little detail that every step in it shows.
    pub smooth_quality: u8,
    /// The longest side of the result; a smaller picture keeps its size.
    pub long_edge: u32,
    /// The least the other side is left with, or text in a long screenshot could not be read.
    pub short_edge: u32,
    pub sampling: SamplingFactor,
    pub tables: TableKind,
}

#[derive(Debug, Clone, Copy)]
pub enum TableKind {
    Standard,
    MsSsim,
    PsnrHvs,
    ImageMagick,
}

pub const DEFAULT: Settings = Settings {
    quality: 90,
    smooth_quality: 97,
    long_edge: 4096,
    short_edge: 2160,
    sampling: SamplingFactor::F_2_2,
    tables: TableKind::MsSsim,
};

/// Under this many bits for ten pixels a result is a soft gradient or close to it.
const SMOOTH_BITS: usize = 3;

impl Settings {
    /// As they apply to one picture: how long it may stay, and never less colour resolution than
    /// it came with. A PNG, BMP or TIFF can hold coloured text and game pictures, which halved
    /// colour blurs.
    pub(super) fn for_picture(self, picture: &Candidate) -> Self {
        let sampling = match picture.kind {
            Kind::Png | Kind::Bmp | Kind::Tiff => SamplingFactor::F_1_1,
            Kind::Jpeg => match picture.chroma {
                (0..=1, 0..=1) => SamplingFactor::F_1_1,
                (0..=1, _) => SamplingFactor::F_1_2,
                (_, 0..=1) => SamplingFactor::F_2_1,
                _ => self.sampling,
            },
            _ => self.sampling,
        };
        let is_lossless = matches!(picture.kind, Kind::Png | Kind::Bmp | Kind::Tiff);
        Self {
            smooth_quality: if is_lossless {
                self.smooth_quality
            } else {
                self.quality
            },
            long_edge: self.long_edge_of(picture.width, picture.height),
            sampling,
            ..self
        }
    }

    fn long_edge_of(&self, width: u32, height: u32) -> u32 {
        let (long, short) = (width.max(height), width.min(height).max(1));
        let readable = u64::from(long) * u64::from(self.short_edge) / u64::from(short);
        let readable = u32::try_from(readable).unwrap_or(u32::MAX);
        self.long_edge.max(readable.min(long))
    }
}

const XMP_ID: &[u8] = b"http://ns.adobe.com/xap/1.0/\0";
const MAX_APP_SEGMENT: usize = 65_000;

/// The photograph as a JPEG, upright and at most `settings.long_edge` on a side.
pub fn encode(decoded: Decoded, metadata: Metadata, settings: &Settings) -> Option<Vec<u8>> {
    let Decoded {
        image,
        icc,
        exif: source_exif,
        xmp,
        orientation,
    } = decoded;
    let mut upright = shrink(image, settings.long_edge)?;
    apply_orientation(&mut upright, orientation);
    let (width, height) = (upright.width(), upright.height());
    let size = (u16::try_from(width).ok()?, u16::try_from(height).ok()?);
    let is_gray = upright.color().channel_count() <= 2;
    let bytes = if is_gray {
        upright.into_luma8().into_raw()
    } else {
        upright.into_rgb8().into_raw()
    };
    let pixels = Pixels {
        bytes: &bytes,
        size,
        is_gray,
    };
    let icc = icc.filter(|p| p.len() < 16 * MAX_APP_SEGMENT);
    let (exif, xmp) = (source_exif.as_deref(), xmp.as_deref());
    let extra = metadata_segments(exif, xmp, metadata, (width, height));
    let write = |quality| {
        let mut out = Vec::with_capacity(bytes.len() / 8);
        let mut encoder = Encoder::new(&mut out, quality);
        encoder.set_sampling_factor(settings.sampling);
        encoder.set_progressive(true);
        encoder.set_optimized_huffman_tables(true);
        encoder.set_quantization_tables(tables(settings.tables), tables(settings.tables));
        if let Some(icc) = icc.as_deref() {
            encoder.add_icc_profile(icc).ok()?;
        }
        for (segment, data) in &extra {
            encoder.add_app_segment(*segment, data.clone()).ok()?;
        }
        encoder.encode_image(pixels).ok()?;
        Some(out)
    };
    let made = write(settings.quality)?;
    let is_smooth = made.len() * 80 < width as usize * height as usize * SMOOTH_BITS;
    if is_smooth && settings.smooth_quality > settings.quality {
        return write(settings.smooth_quality);
    }
    Some(made)
}

/// The pixels as the encoder asks for them. Its own `encode` brings code for nine kinds of pixels
/// into the server's binary, and two are needed.
#[derive(Clone, Copy)]
struct Pixels<'a> {
    bytes: &'a [u8],
    size: (u16, u16),
    is_gray: bool,
}

impl ImageBuffer for Pixels<'_> {
    fn get_jpeg_color_type(&self) -> JpegColorType {
        match self.is_gray {
            true => JpegColorType::Luma,
            false => JpegColorType::Ycbcr,
        }
    }

    fn width(&self) -> u16 {
        self.size.0
    }

    fn height(&self) -> u16 {
        self.size.1
    }

    fn fill_buffers(&self, y: u16, buffers: &mut [Vec<u8>; 4]) {
        let row = usize::from(self.size.0) * if self.is_gray { 1 } else { 3 };
        let line = &self.bytes[usize::from(y) * row..][..row];
        if self.is_gray {
            buffers[0].extend_from_slice(line);
            return;
        }
        for &[r, g, b] in line.as_chunks::<3>().0 {
            let (y, cb, cr) = rgb_to_ycbcr(r, g, b);
            buffers[0].push(y);
            buffers[1].push(cb);
            buffers[2].push(cr);
        }
    }
}

fn tables(kind: TableKind) -> QuantizationTableType {
    match kind {
        TableKind::Standard => QuantizationTableType::Default,
        TableKind::MsSsim => QuantizationTableType::CustomMsSsim,
        TableKind::PsnrHvs => QuantizationTableType::CustomPsnrHvs,
        TableKind::ImageMagick => QuantizationTableType::ImageMagick,
    }
}

/// The APP1 blocks the policy lets through, already describing the upright, resized pixels.
fn metadata_segments(
    exif_block: Option<&[u8]>,
    xmp: Option<&[u8]>,
    metadata: Metadata,
    dimensions: (u32, u32),
) -> Vec<(u8, Vec<u8>)> {
    let rewrite = Rewrite {
        orientation: Some(1),
        dimensions: Some(dimensions),
    };
    let tiff = match (metadata, exif_block) {
        (Metadata::Keep, Some(block)) => Some(exif::patched(block, rewrite)),
        (Metadata::RemoveLocation, Some(block)) => exif::without_location(block, rewrite),
        _ => None,
    };
    let mut out = Vec::new();
    if let Some(tiff) = tiff.filter(|t| t.len() + 6 <= MAX_APP_SEGMENT) {
        let mut segment = Vec::new();
        push_app1(&mut segment, &tiff);
        out.push((1, segment[4..].to_vec()));
    }
    if metadata == Metadata::Keep
        && let Some(xmp) = xmp.filter(|x| x.len() + XMP_ID.len() <= MAX_APP_SEGMENT)
    {
        out.push((1, [XMP_ID, xmp].concat()));
    }
    out
}

/// The picture scaled down so its longest side is at most `long_edge`.
fn shrink(image: DynamicImage, long_edge: u32) -> Option<DynamicImage> {
    let (w, h) = (image.width(), image.height());
    if w.max(h) <= long_edge {
        return Some(image);
    }
    let scale = f64::from(long_edge) / f64::from(w.max(h));
    let nw = ((f64::from(w) * scale).round() as u32).max(1);
    let nh = ((f64::from(h) * scale).round() as u32).max(1);
    Some(if image.color().channel_count() <= 2 {
        let mut small = GrayImage::new(nw, nh);
        scale_into::<U8>(&image.into_luma8(), (w, h), &mut small, (nw, nh))?;
        DynamicImage::ImageLuma8(small)
    } else {
        let mut small = RgbImage::new(nw, nh);
        scale_into::<U8x3>(&image.into_rgb8(), (w, h), &mut small, (nw, nh))?;
        DynamicImage::ImageRgb8(small)
    })
}

/// Scales `source` into `target`, both of the pixels `P`. Naming the kind here, where
/// `Resizer::resize` would find it out as it runs, leaves the code for the other eleven kinds
/// out of the binary.
fn scale_into<P: PixelTrait + InnerPixel>(
    source: &[u8],
    (w, h): (u32, u32),
    target: &mut [u8],
    (nw, nh): (u32, u32),
) -> Option<()> {
    let source = TypedImageRef::<P>::from_buffer(w, h, source).ok()?;
    let mut target = TypedImage::<P>::from_buffer(nw, nh, target).ok()?;
    let options = ResizeOptions::new().resize_alg(ResizeAlg::Convolution(FilterType::Lanczos3));
    let done = Resizer::new().resize_typed(&source, &mut target, &options);
    done.ok()
}
