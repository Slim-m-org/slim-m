// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET /attachments/{id}?w=N`: a bounded-size preview of a still image, or the
//! first frame of a gif, so an inline tile does not download the original.
//! Anything that cannot or need not shrink falls through to the stored
//! original, which is always a correct answer to the same request. One that
//! falls through because deriving failed is marked so it is not cached.

use axum::http::HeaderMap;
use axum::response::Response;
use tokio::io::{AsyncReadExt, AsyncSeekExt};

use crate::media::preview::{Preview, Variant, bucket_for};
use crate::media::{Media, sniff_content_type};
use crate::store::AttachmentSummary;

/// What a preview request asks for.
pub(super) struct Request {
    pub width: u32,
    /// Also answer an animated WebP or PNG with its first frame, which a gif always gets.
    pub still: bool,
}

/// What answers a preview request.
pub(super) enum Served {
    /// The derived preview.
    Preview(Response),
    /// The original, which is the preview for this file.
    Original,
    /// The original, standing in because the preview could not be derived or read right now, so
    /// it must not be cached as this URL's answer.
    Fallback,
}

/// The derived response for `width`, or which original to serve in its place.
pub(super) async fn serve(
    media: &Media,
    attachment_id: &str,
    meta: &AttachmentSummary,
    request: Request,
    headers: &HeaderMap,
) -> Served {
    let original = media.attachment_blob(attachment_id);
    let variant = match (meta.content_type.as_str(), request.still) {
        ("image/gif", _) => Variant::Still,
        ("image/jpeg", _) => Variant::Preview,
        ("image/png" | "image/webp", true) => media.previews().variant_for(&original).await,
        ("image/png" | "image/webp", false) => Variant::Preview,
        _ => return Served::Original,
    };
    let resolved = media
        .previews()
        .resolve(attachment_id, &original, bucket_for(request.width), variant)
        .await;
    let derived = match resolved {
        Ok(Preview::Derived(derived)) => derived,
        Ok(Preview::Original) => return Served::Original,
        Ok(Preview::Deferred) => return Served::Fallback,
        Err(err) => {
            tracing::warn!(error = %err, attachment = %attachment_id, "could not derive an attachment preview");
            return Served::Fallback;
        }
    };
    serve_derived(derived, attachment_id, meta, headers)
        .await
        .map_or(Served::Fallback, Served::Preview)
}

async fn serve_derived(
    derived: crate::media::BlobRef,
    attachment_id: &str,
    meta: &AttachmentSummary,
    headers: &HeaderMap,
) -> Option<Response> {
    let unreadable = |err: std::io::Error| {
        tracing::warn!(%err, attachment = %attachment_id, "a derived preview could not be read");
    };
    let mut file = derived.open().await.map_err(unreadable).ok()?;
    let total_len = file.len();
    let mut prefix = [0u8; 16];
    let read = file.read(&mut prefix).await.map_err(unreadable).ok()?;
    file.seek(std::io::SeekFrom::Start(0))
        .await
        .map_err(unreadable)
        .ok()?;
    let content_type = sniff_content_type(&prefix[..read])?;
    let range = headers
        .get(axum::http::header::RANGE)
        .and_then(|v| v.to_str().ok());
    super::attachment_range::serve_ranged(
        file,
        total_len,
        range,
        content_type,
        &preview_filename(&meta.filename, content_type),
        attachment_id,
    )
    .await
    .ok()
}

/// The original's name with the extension of the type the preview is in.
fn preview_filename(filename: &str, content_type: &str) -> String {
    let stem = filename.rsplit_once('.').map_or(filename, |(stem, _)| stem);
    let extension = if content_type == "image/webp" {
        "webp"
    } else {
        "jpg"
    };
    format!("{stem}.{extension}")
}

#[cfg(test)]
mod tests {
    use super::preview_filename;

    #[test]
    fn the_extension_follows_the_preview_type() {
        assert_eq!(preview_filename("holiday.PNG", "image/jpeg"), "holiday.jpg");
        assert_eq!(preview_filename("noext", "image/webp"), "noext.webp");
    }
}
