// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Shrinks an uploaded profile picture to the largest size any client draws it at.

use std::io::Cursor;

use image::codecs::jpeg::JpegEncoder;
use image::{DynamicImage, ImageFormat};

use super::image_header::inspect;
use super::preview_derive::decode;
use super::preview_scale::fit;

/// Longest side an avatar or Space icon is stored at.
pub const AVATAR_SIDE: u32 = 512;

/// Longest side a profile or Space banner is stored at.
pub const BANNER_SIDE: u32 = 1280;

const JPEG_QUALITY: u8 = 88;

/// Why a profile picture could not be fitted.
#[derive(Debug)]
pub enum FitError {
    /// No decode turn came up in time; the upload should be retried, not stored unshrunk with its metadata.
    Busy,
    Failed(anyhow::Error),
}

/// `bytes` fitted within `max_side`; a picture already that small, a moving one, or one that
/// cannot be re-encoded is returned as it came. A decoder that panics is an error, never an empty picture.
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
    if header.animated || header.width.max(header.height) <= max_side {
        return bytes;
    }
    let jpeg = header.content_type == "image/jpeg";
    let Some((full, orientation)) = decode(&bytes) else {
        return bytes;
    };
    let mut fitted = fit(&full, max_side);
    fitted.apply_orientation(orientation);
    encode(&fitted, jpeg).unwrap_or(bytes)
}

fn encode(img: &DynamicImage, jpeg: bool) -> Option<Vec<u8>> {
    let mut out = Cursor::new(Vec::new());
    if jpeg {
        let rgb = img.to_rgb8();
        JpegEncoder::new_with_quality(&mut out, JPEG_QUALITY)
            .encode_image(&rgb)
            .ok()?;
    } else {
        img.write_to(&mut out, ImageFormat::Png).ok()?;
    }
    Some(out.into_inner())
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::{ImageBuffer, Rgb};

    fn png(side: u32) -> Vec<u8> {
        let img = ImageBuffer::from_pixel(side, side, Rgb([10u8, 120, 200]));
        let mut out = Cursor::new(Vec::new());
        DynamicImage::ImageRgb8(img)
            .write_to(&mut out, ImageFormat::Png)
            .unwrap();
        out.into_inner()
    }

    #[test]
    fn a_large_picture_is_stored_at_the_target_size() {
        let shrunk = shrink(png(2000), AVATAR_SIDE);
        let header = inspect(&shrunk).expect("still a picture");
        assert_eq!((header.width, header.height), (AVATAR_SIDE, AVATAR_SIDE));
    }

    #[test]
    fn a_small_picture_is_left_alone() {
        let small = png(300);
        assert_eq!(shrink(small.clone(), AVATAR_SIDE), small);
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
