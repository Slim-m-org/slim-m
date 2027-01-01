// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

use image::{DynamicImage, ImageFormat, RgbImage};

use super::tests::{jpeg_with, photo, png_bytes, run, sample_exif, screenshot};
use super::*;

pub(super) fn shrunk(bytes: &[u8]) -> Option<Compressed> {
    let candidate = inspect(shrinkable_kind(bytes)?, bytes)?;
    shrink(candidate, bytes, Metadata::Keep)
}

pub(super) fn saved_as(image: &RgbImage, format: ImageFormat) -> Vec<u8> {
    let mut out = std::io::Cursor::new(Vec::new());
    let image = DynamicImage::ImageRgb8(image.clone());
    image.write_to(&mut out, format).unwrap();
    out.into_inner()
}

/// The quality of a source whose copy at the shipped settings is only just smaller.
fn source_that_barely_shrinks() -> Vec<u8> {
    let picture = photo(640, 480);
    let barely = (60..100).find_map(|quality| {
        let source = jpeg_with(&picture, quality, None);
        let candidate = inspect(Kind::Jpeg, &source)?;
        let policy = Policy {
            extensions: Vec::new(),
            metadata: Metadata::Keep,
        };
        let made = recompress_photo(candidate, &source, &policy, &DEFAULT_SETTINGS)?.bytes;
        let is_barely = made.len() < source.len() && !saves_enough(made.len(), source.len());
        is_barely.then_some(source)
    });
    barely.expect("some quality leaves a small saving")
}

#[test]
fn a_jpeg_is_not_made_again_for_less_than_a_tenth() {
    let source = source_that_barely_shrinks();
    assert!(run(&source, Metadata::Keep).is_none(), "an upload");
    assert!(shrunk(&source).is_none(), "a stored file");
}

#[test]
fn a_stored_heic_is_left_alone() {
    let source = include_bytes!("../../../tests/fixtures/tiny.heic");
    assert!(shrinkable_kind(source).is_none());
}

#[test]
fn a_photo_from_a_png_keeps_its_full_colour_resolution() {
    let made = shrunk(&png_bytes(&photo(320, 240))).unwrap();
    assert_eq!(made.content_type, "image/jpeg");
    assert_eq!(luma_sampling(&made.bytes), (1, 1));
}

/// The luma component's factors in the frame header; 2 by 2 halves the colour both ways.
pub(super) fn luma_sampling(jpeg: &[u8]) -> (u8, u8) {
    let at = jpeg
        .windows(2)
        .position(|it| it == [0xFF, 0xC2] || it == [0xFF, 0xC0])
        .unwrap();
    let factors = jpeg[at + 11];
    (factors >> 4, factors & 15)
}

#[test]
fn a_stored_file_is_not_changed_to_only_drop_its_metadata() {
    let source = jpeg_with(&photo(160, 120), 50, Some(&sample_exif(6)));
    let candidate = inspect(Kind::Jpeg, &source).unwrap();
    assert!(shrink(candidate, &source, Metadata::RemoveAll).is_none());
}

#[test]
fn a_bmp_and_a_tiff_follow_the_rules_of_a_png() {
    for format in [ImageFormat::Bmp, ImageFormat::Tiff] {
        let drawing = shrunk(&saved_as(&screenshot(), format)).unwrap();
        assert_eq!(drawing.content_type, "image/png", "{format:?}");
        let decoded = image::load_from_memory(&drawing.bytes).unwrap().to_rgb8();
        assert_eq!(decoded.as_raw(), screenshot().as_raw(), "{format:?}");
        let photo = shrunk(&saved_as(&photo(320, 240), format)).unwrap();
        assert_eq!(photo.content_type, "image/jpeg", "{format:?}");
    }
}

#[test]
fn a_whole_result_is_told_from_a_cut_or_another_picture() {
    let source = jpeg_with(&photo(640, 480), 98, Some(&sample_exif(6)));
    let candidate = inspect(Kind::Jpeg, &source).unwrap();
    let made = shrink(candidate, &source, Metadata::Keep).unwrap().bytes;
    assert!(is_whole(candidate, &made), "upright, so its sides swapped");
    assert!(!is_whole(candidate, &made[..made.len() / 2]));
    assert!(!is_whole(candidate, &made[..64]));
    assert!(!is_whole(candidate, b""));
    let other = jpeg_with(&photo(320, 480), 90, None);
    assert!(!is_whole(candidate, &other));
}

#[test]
fn a_whole_result_of_a_huge_photo_has_the_capped_size() {
    let source = jpeg_with(&photo(4300, 2400), 98, None);
    let candidate = inspect(Kind::Jpeg, &source).unwrap();
    let made = shrink(candidate, &source, Metadata::Keep).unwrap().bytes;
    assert_eq!(image::load_from_memory(&made).unwrap().width(), 4096);
    assert!(is_whole(candidate, &made));
}

#[test]
fn a_broken_picture_is_left_alone() {
    let whole = jpeg_with(&photo(640, 480), 98, None);
    for cut in [0, 3, 20, 200, whole.len() / 2] {
        assert!(shrunk(&whole[..cut]).is_none(), "cut at {cut}");
    }
    let png = png_bytes(&photo(320, 240));
    assert!(shrunk(&png[..png.len() / 2]).is_none());
}
