// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Shrinks an uploaded profile picture to the largest size any client draws it at, and stores a
//! PNG in a smaller format: every member of a Space downloads and holds these.

use super::image_header::{inspect, png_has_own_colours};
use super::preview_derive::{decode, encode};
use super::preview_scale::fit;

/// Longest side an avatar or Space icon is stored at.
pub const AVATAR_SIDE: u32 = 512;

/// Longest side a profile or Space banner, or a call tile's own picture, is stored at.
pub const BANNER_SIDE: u32 = 1280;

/// Looked at beside its source at the 512 pixels an avatar is stored at, no difference shows.
const JPEG_QUALITY: u8 = 90;

/// A PNG that fits and weighs less than this is not worth encoding again.
const KEEP_BELOW: usize = 32 * 1024;

/// Why a profile picture could not be fitted.
#[derive(Debug)]
pub enum FitError {
    /// No decode turn came up in time; the upload should be retried, not stored unshrunk with its metadata.
    Busy,
    Failed(anyhow::Error),
}

/// `bytes` fitted within `max_side`, a PNG as a JPEG or lossless WebP where that is smaller. A
/// moving picture, or one that cannot be re-encoded, is returned as it came. A decoder that panics is an error, never an empty picture.
pub async fn fit_profile_image(bytes: Vec<u8>, max_side: u32) -> Result<Vec<u8>, FitError> {
    fit_within(bytes, max_side, DECODE_WAIT).await
}

/// One decode at a time: a decoded raster can be about 300 MB and this path has no memory budget.
static DECODES: tokio::sync::Semaphore = tokio::sync::Semaphore::const_new(1);

/// How long an upload waits for its turn before it is refused as busy.
const DECODE_WAIT: std::time::Duration = std::time::Duration::from_secs(5);

async fn fit_within(
    bytes: Vec<u8>,
    max_side: u32,
    wait: std::time::Duration,
) -> Result<Vec<u8>, FitError> {
    let Ok(Ok(permit)) = tokio::time::timeout(wait, DECODES.acquire()).await else {
        return Err(FitError::Busy);
    };
    fit_with(bytes, move |bytes| {
        let _turn = permit;
        shrink(bytes, max_side)
    })
    .await
    .map_err(FitError::Failed)
}

async fn fit_with(
    bytes: Vec<u8>,
    work: impl FnOnce(Vec<u8>) -> Vec<u8> + Send + 'static,
) -> anyhow::Result<Vec<u8>> {
    crate::http::panic_guard::spawn_blocking_contained(move || work(bytes))
        .await
        .map_err(|_| anyhow::anyhow!("profile image resize panicked"))
}

fn shrink(bytes: Vec<u8>, max_side: u32) -> Vec<u8> {
    let Some(header) = inspect(&bytes) else {
        return bytes;
    };
    let fits = header.width.max(header.height) <= max_side;
    let png = header.content_type == "image/png";
    let keep = !png || bytes.len() < KEEP_BELOW || png_has_own_colours(&bytes);
    if header.animated || (fits && keep) {
        return bytes;
    }
    let Some((full, orientation)) = decode(&bytes) else {
        return bytes;
    };
    let mut fitted = if fits { full } else { fit(&full, max_side) };
    fitted.apply_orientation(orientation);
    match encode(&fitted, header.content_type != "image/jpeg", JPEG_QUALITY) {
        Some(smaller) if !fits || smaller.len() < bytes.len() => smaller,
        _ => bytes,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::{DynamicImage, ImageBuffer, ImageFormat, Rgb, Rgba};
    use std::io::Cursor;

    fn png(side: u32) -> Vec<u8> {
        let img = ImageBuffer::from_pixel(side, side, Rgb([10u8, 120, 200]));
        png_of(DynamicImage::ImageRgb8(img))
    }

    fn png_of(img: DynamicImage) -> Vec<u8> {
        let mut out = Cursor::new(Vec::new());
        img.write_to(&mut out, ImageFormat::Png).unwrap();
        out.into_inner()
    }

    /// Detail in every pixel, as a photo has.
    fn photo(side: u32) -> DynamicImage {
        DynamicImage::ImageRgb8(ImageBuffer::from_fn(side, side, |x, y| {
            let grain = (x * 31 + y * 17 + x * y % 23) % 13;
            Rgb([
                (x / 3 + grain) as u8,
                (y / 3 + grain) as u8,
                (90 + grain) as u8,
            ])
        }))
    }

    #[test]
    fn a_large_picture_is_stored_at_the_target_size() {
        let shrunk = shrink(png(2000), AVATAR_SIDE);
        let header = inspect(&shrunk).expect("still a picture");
        assert_eq!((header.width, header.height), (AVATAR_SIDE, AVATAR_SIDE));
    }

    #[test]
    fn a_photo_sent_as_png_is_stored_as_jpeg() {
        let sent = png_of(photo(512));
        let stored = shrink(sent.clone(), AVATAR_SIDE);
        let header = inspect(&stored).unwrap();
        assert_eq!(header.content_type, "image/jpeg");
        assert_eq!((header.width, header.height), (512, 512));
        assert!(
            stored.len() * 2 < sent.len(),
            "{} of {}",
            stored.len(),
            sent.len()
        );
    }

    /// One of four values, with no pattern a PNG could shorten.
    fn speckle(x: u32, y: u32) -> u8 {
        let mixed = (x ^ y.wrapping_mul(0x9E37_79B9)).wrapping_mul(0x85EB_CA6B);
        [20, 90, 160, 230][((mixed ^ (mixed >> 13)) >> 7) as usize % 4]
    }

    #[test]
    fn flat_graphics_and_see_through_pictures_lose_nothing() {
        let logo = DynamicImage::ImageRgb8(ImageBuffer::from_fn(512, 512, |x, y| {
            Rgb([speckle(x, y), 40, 90])
        }));
        let see_through = DynamicImage::ImageRgba8(ImageBuffer::from_fn(512, 512, |x, y| {
            Rgba([speckle(x, y), 60, 30, (y / 2) as u8])
        }));
        for picture in [logo, see_through] {
            let sent = png_of(picture.clone());
            assert!(sent.len() > KEEP_BELOW);
            let stored = shrink(sent, AVATAR_SIDE);
            assert_eq!(inspect(&stored).unwrap().content_type, "image/webp");
            let read = image::load_from_memory(&stored).unwrap();
            assert_eq!(read.to_rgba8(), picture.to_rgba8());
        }
    }

    #[test]
    fn a_picture_that_gains_nothing_is_left_alone() {
        let small = png(300);
        assert!(small.len() < KEEP_BELOW);
        assert_eq!(shrink(small.clone(), AVATAR_SIDE), small);
        let mut jpeg = Cursor::new(Vec::new());
        photo(300).write_to(&mut jpeg, ImageFormat::Jpeg).unwrap();
        let jpeg = jpeg.into_inner();
        assert_eq!(shrink(jpeg.clone(), AVATAR_SIDE), jpeg);
    }

    type Chunk<'a> = (&'a [u8; 4], &'a [u8]);

    /// The photo as a PNG with these chunks ahead of its pixels.
    fn with_chunks(chunks: &[Chunk]) -> Vec<u8> {
        let mut png = png_of(photo(300));
        let mut added = Vec::new();
        for (kind, body) in chunks {
            let checked = [&kind[..], body].concat();
            added.extend((body.len() as u32).to_be_bytes());
            added.extend(&checked);
            added.extend(crc32(&checked).to_be_bytes());
        }
        let after_header = 33;
        png.splice(after_header..after_header, added);
        png
    }

    fn crc32(bytes: &[u8]) -> u32 {
        !bytes.iter().fold(!0, |sum, byte| {
            (0..8).fold(sum ^ u32::from(*byte), |sum, _| {
                (sum >> 1) ^ (0xEDB8_8320 & (sum & 1).wrapping_neg())
            })
        })
    }

    #[test]
    fn a_png_with_colours_of_its_own_is_left_alone() {
        let gamma: Chunk = (b"gAMA", &100_000u32.to_be_bytes());
        let primaries: Chunk = (b"cHRM", &[0, 0, 0x7A, 0x26].repeat(8));
        let profile: Chunk = (b"iCCP", b"p\0\0x");
        let text: Chunk = (b"tEXt", b"Comment\0before the IDAT chunk");
        for chunks in [
            &[profile][..],
            &[text, profile],
            &[(b"cICP", &[12, 13, 0, 1])],
            &[gamma],
            &[primaries],
        ] {
            let sent = with_chunks(chunks);
            assert!(sent.len() > KEEP_BELOW);
            assert_eq!(shrink(sent.clone(), AVATAR_SIDE), sent);
        }
        let usual = with_chunks(&[(b"sRGB", &[0]), gamma, primaries]);
        let stored = shrink(usual, AVATAR_SIDE);
        assert_eq!(inspect(&stored).unwrap().content_type, "image/jpeg");
    }

    #[tokio::test]
    async fn an_upload_that_waits_too_long_for_its_turn_is_refused_not_stored_as_sent() {
        let big = png(2000);
        let turn = DECODES.acquire().await.unwrap();
        let refused = fit_within(
            big.clone(),
            AVATAR_SIDE,
            std::time::Duration::from_millis(30),
        )
        .await;
        assert!(matches!(refused, Err(FitError::Busy)));
        drop(turn);
        let shrunk = fit_within(big.clone(), AVATAR_SIDE, DECODE_WAIT)
            .await
            .unwrap();
        assert_ne!(shrunk, big);
    }

    #[tokio::test]
    async fn a_panicking_resize_is_an_error_not_an_empty_picture() {
        crate::http::panic_guard::install_hook();
        let result = fit_with(png(10), |_| panic!("decoder blew up")).await;
        assert!(result.is_err());
    }

    #[tokio::test]
    async fn a_resize_that_succeeds_returns_its_bytes() {
        let kept = fit_with(png(10), |bytes| bytes).await.expect("fits");
        assert_eq!(kept, png(10));
    }

    #[test]
    fn bytes_that_are_not_a_picture_are_left_alone() {
        assert_eq!(shrink(b"nope".to_vec(), AVATAR_SIDE), b"nope");
    }
}
