// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The picture of somebody who has none, at `/embed/avatars/{number}.png`.
//!
//! Libraries build this address themselves from a person's number, and bots load
//! it like any other picture: some draw it into a card, some at their start.

use std::io::Cursor;
use std::sync::LazyLock;

use axum::body::Bytes;
use axum::extract::Path;
use axum::http::StatusCode;
use axum::http::header::{CACHE_CONTROL, CONTENT_TYPE};
use axum::response::{IntoResponse, Response};
use image::{ImageFormat, Rgb, RgbImage};

/// As wide and high as Discord's, so a bot's layout fits.
const SIDE: u32 = 256;

const GROUNDS: [[u8; 3]; 6] = [
    [92, 107, 192],
    [109, 120, 135],
    [67, 145, 108],
    [190, 134, 52],
    [192, 86, 90],
    [172, 88, 146],
];

static DRAWN: LazyLock<Vec<Bytes>> = LazyLock::new(|| GROUNDS.map(draw).to_vec());

pub(super) async fn picture(Path(name): Path<String>) -> Response {
    let number = name.strip_suffix(".png").and_then(|n| n.parse().ok());
    match number {
        Some(number) => drawn(number),
        None => StatusCode::NOT_FOUND.into_response(),
    }
}

pub(super) fn exists(number: usize) -> bool {
    number < GROUNDS.len()
}

pub(crate) fn drawn(number: usize) -> Response {
    let Some(drawn) = DRAWN.get(number) else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let headers = [
        (CONTENT_TYPE, "image/png"),
        (CACHE_CONTROL, "public, max-age=86400"),
    ];
    (headers, drawn.clone()).into_response()
}

/// A plain head and shoulders.
fn draw(ground: [u8; 3]) -> Bytes {
    let light = ground.map(|c| c + (255 - c) / 4 * 3);
    let inside = |x: u32, y: u32, middle: i64, radius: i64| {
        let (across, down) = (i64::from(x) - 128, i64::from(y) - middle);
        across * across + down * down <= radius * radius
    };
    let drawing = RgbImage::from_fn(SIDE, SIDE, |x, y| {
        let person = inside(x, y, 100, 44) || inside(x, y, 240, 80);
        Rgb(if person { light } else { ground })
    });
    let mut file = Cursor::new(Vec::new());
    drawing
        .write_to(&mut file, ImageFormat::Png)
        .expect("a picture drawn here can be written to memory");
    file.into_inner().into()
}
