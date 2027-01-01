// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Pictures in a format the bot that asks can read.
//!
//! Many bots draw pictures with tools that read PNG and JPEG alone, and ask for `.png`. Some
//! pictures are stored as WebP, which those tools cannot open. A stored PNG or JPEG goes out as
//! it is whatever was asked for, since every one of them reads both.

use axum::body::{Body, to_bytes};
use axum::http::header::CONTENT_TYPE;
use axum::http::{HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};

use crate::media::{FitError, as_png};

/// Whether an address ends in a format that every tool reads.
fn wants_plain(picture: &str) -> bool {
    let format = picture.rsplit_once('.').map_or("", |(_, format)| format);
    ["png", "jpg", "jpeg"]
        .iter()
        .any(|plain| format.eq_ignore_ascii_case(plain))
}

/// `answer` with its picture as a PNG, if `picture` asks for a plain format and it is a WebP.
pub(super) async fn as_asked(picture: &str, answer: impl IntoResponse) -> Response {
    let answer = answer.into_response();
    let is_webp = answer
        .headers()
        .get(CONTENT_TYPE)
        .is_some_and(|kind| kind == "image/webp");
    if !is_webp || !wants_plain(picture) {
        return answer;
    }
    let (mut head, body) = answer.into_parts();
    // Already whole in memory, so there is no more of it than was read from the disk.
    let Ok(stored) = to_bytes(body, usize::MAX).await else {
        return StatusCode::INTERNAL_SERVER_ERROR.into_response();
    };
    match as_png(stored.to_vec()).await {
        Ok(Some(png)) => {
            head.headers
                .insert(CONTENT_TYPE, HeaderValue::from_static("image/png"));
            Response::from_parts(head, Body::from(png))
        }
        Ok(None) => Response::from_parts(head, Body::from(stored)),
        Err(FitError::Busy) => StatusCode::SERVICE_UNAVAILABLE.into_response(),
        Err(FitError::Failed(error)) => {
            tracing::warn!(%error, "a stored picture was not written as PNG");
            StatusCode::INTERNAL_SERVER_ERROR.into_response()
        }
    }
}
