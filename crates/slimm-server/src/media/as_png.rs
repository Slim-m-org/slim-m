// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A stored picture written again as a PNG, for a reader that knows no WebP.

use std::io::Cursor;
use std::time::Duration;

use image::ImageFormat;
use tokio::sync::Semaphore;

use super::preview_derive::decode;
use super::profile_image::FitError;

/// One at a time, apart from uploads: whoever loads pictures must not hold up somebody who sends one.
static TURNS: Semaphore = Semaphore::const_new(1);

const WAIT: Duration = Duration::from_secs(5);

/// `bytes` as a PNG, the first frame of a moving picture; `None` where they cannot be read.
pub async fn as_png(bytes: Vec<u8>) -> Result<Option<Vec<u8>>, FitError> {
    let Ok(Ok(turn)) = tokio::time::timeout(WAIT, TURNS.acquire()).await else {
        return Err(FitError::Busy);
    };
    crate::http::panic_guard::spawn_blocking_contained(move || {
        let _turn = turn;
        written(&bytes)
    })
    .await
    .map_err(|_| FitError::Failed(anyhow::anyhow!("writing a picture as PNG panicked")))
}

fn written(bytes: &[u8]) -> Option<Vec<u8>> {
    let (mut picture, orientation) = decode(bytes)?;
    picture.apply_orientation(orientation);
    let mut out = Cursor::new(Vec::new());
    picture.write_to(&mut out, ImageFormat::Png).ok()?;
    Some(out.into_inner())
}
