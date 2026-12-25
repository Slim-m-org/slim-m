// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Serving a stored attachment's bytes back with HTTP range support, split out
//! of [`super::attachments`] so that file holds the upload/fetch handlers and
//! this one holds the RFC 9110 `Range` arithmetic and the streamed response it
//! builds. Every response still routes through
//! [`super::asset_response::apply_asset_headers`], so a ranged body carries the
//! same security headers a whole one does.

use std::io::SeekFrom;

use axum::body::Body;
use axum::http::{HeaderMap, HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Response};
use futures_util::StreamExt as _;
use tokio::io::{AsyncReadExt, AsyncSeekExt};
use tokio_util::io::ReaderStream;

use super::asset_response::apply_asset_headers;
use super::error::ApiError;

/// Bytes read per chunk of a streamed body: 4 KiB costs a blocking-pool hop per read, and every
/// open download holds a few chunks, so a bigger one multiplies what each slow reader costs.
const STREAM_CHUNK: usize = 64 * 1024;

/// The byte range a `Range` header resolves to against a known total length.
pub(crate) enum ByteRange {
    /// No usable range: serve the whole body as `200`. Covers an absent header
    /// and, per RFC 9110, a header this server chooses not to honour (a
    /// multi-range request, or a syntactically invalid one), which a client
    /// must accept as a full response.
    Full,
    /// A single satisfiable range, both bounds inclusive: serve `206`.
    Partial { start: u64, end: u64 },
    /// A syntactically valid range that no part of the body can satisfy: serve
    /// `416` so the client learns the length rather than retrying blindly.
    Unsatisfiable,
}

/// The one range a `Range` value names, before the length of the body is known.
enum RangeSpec {
    /// `-N`: the final N bytes.
    Suffix(u64),
    /// `start-` or `start-end`, inclusive.
    From { start: u64, end: Option<u64> },
}

/// Reads a `Range` value following RFC 9110: only `bytes` units and a single range. `None` for
/// anything else, which falls back to a full response rather than an error.
fn parse_spec(header: Option<&str>) -> Option<RangeSpec> {
    let spec = header?.trim().strip_prefix("bytes=")?;
    // A comma means multiple ranges; serve the whole body, not a multipart/byteranges response.
    if spec.contains(',') {
        return None;
    }
    let (start, end) = spec.split_once('-')?;
    match (start.trim(), end.trim()) {
        ("", suffix) => suffix.parse().ok().map(RangeSpec::Suffix),
        (start, end) => Some(RangeSpec::From {
            start: start.parse().ok()?,
            end: match end {
                "" => None,
                end => Some(end.parse().ok()?),
            },
        }),
    }
}

/// Resolves a `Range` request-header value against `total`.
pub(crate) fn parse_range(header: Option<&str>, total: u64) -> ByteRange {
    let Some(spec) = parse_spec(header) else {
        return ByteRange::Full;
    };
    let last = total.saturating_sub(1);
    let (start, end) = match spec {
        // The final 0 bytes request nothing satisfiable.
        RangeSpec::Suffix(0) => return ByteRange::Unsatisfiable,
        RangeSpec::Suffix(len) => (total.saturating_sub(len), last),
        RangeSpec::From { start, end } => (start, end.map_or(last, |end| end.min(last))),
    };
    if total == 0 || start >= total || start > end {
        return ByteRange::Unsatisfiable;
    }
    ByteRange::Partial { start, end }
}

/// Whether a `Range` value asks for one range from a given byte past the first, so that no file is
/// ever answered whole for it: a suffix, several ranges or a malformed value can be.
pub(super) fn starts_mid_file(header: Option<&str>) -> bool {
    matches!(
        parse_spec(header),
        Some(RangeSpec::From { start, end }) if start > 0 && end.is_none_or(|end| end >= start)
    )
}

/// Streams an open attachment file as the response, honouring a single
/// `Range`. Always advertises `Accept-Ranges: bytes` and sets an explicit
/// `Content-Length`, neither of which a streamed body carries on its own.
pub(super) async fn serve_ranged<R>(
    mut file: R,
    total_len: u64,
    range_header: Option<&str>,
    content_type: &str,
    filename: &str,
    attachment: &str,
) -> Result<Response, ApiError>
where
    R: tokio::io::AsyncRead + tokio::io::AsyncSeek + Unpin + Send + 'static,
{
    let response = match parse_range(range_header, total_len) {
        ByteRange::Unsatisfiable => {
            let mut response = StatusCode::RANGE_NOT_SATISFIABLE.into_response();
            response.headers_mut().insert(
                header::CONTENT_RANGE,
                HeaderValue::from_str(&format!("bytes */{total_len}"))
                    .unwrap_or_else(|_| HeaderValue::from_static("bytes */0")),
            );
            response
        }
        ByteRange::Full => {
            probe_first_chunk(&mut file, 0, total_len, attachment).await?;
            let stream = ReaderStream::with_capacity(file, STREAM_CHUNK);
            let body = Body::from_stream(logged(stream, 0, attachment));
            let mut response = body.into_response();
            set_content_length(response.headers_mut(), total_len);
            response
        }
        ByteRange::Partial { start, end } => {
            probe_first_chunk(&mut file, start, total_len, attachment).await?;
            let span = end - start + 1;
            let stream = ReaderStream::with_capacity(file.take(span), STREAM_CHUNK);
            let body = Body::from_stream(logged(stream, start, attachment));
            let mut response = body.into_response();
            *response.status_mut() = StatusCode::PARTIAL_CONTENT;
            let headers = response.headers_mut();
            set_content_length(headers, span);
            headers.insert(
                header::CONTENT_RANGE,
                HeaderValue::from_str(&format!("bytes {start}-{end}/{total_len}"))
                    .unwrap_or_else(|_| HeaderValue::from_static("bytes */0")),
            );
            response
        }
    };
    let mut response = response;
    let headers = response.headers_mut();
    headers.insert(header::ACCEPT_RANGES, HeaderValue::from_static("bytes"));
    apply_asset_headers(headers, content_type, filename);
    Ok(response)
}

/// Positions `file` at `start` after reading one byte there, so a damaged first chunk fails
/// before any header says the body is fine.
async fn probe_first_chunk<R>(
    file: &mut R,
    start: u64,
    total_len: u64,
    attachment: &str,
) -> Result<(), ApiError>
where
    R: tokio::io::AsyncRead + tokio::io::AsyncSeek + Unpin,
{
    let probed = async {
        file.seek(SeekFrom::Start(start)).await?;
        if total_len > start {
            file.read_u8().await?;
            file.seek(SeekFrom::Start(start)).await?;
        }
        Ok::<(), std::io::Error>(())
    };
    probed.await.map_err(|err| {
        tracing::error!(%err, attachment, offset = start, "a stored attachment cannot be read");
        ApiError::Internal
    })
}

/// Logs a failure after the status line went out, with where in the file it happened.
fn logged<S>(
    stream: S,
    start: u64,
    attachment: &str,
) -> impl futures_util::Stream<Item = std::io::Result<axum::body::Bytes>> + use<S>
where
    S: futures_util::Stream<Item = std::io::Result<axum::body::Bytes>>,
{
    let attachment = attachment.to_owned();
    let mut offset = start;
    stream.map(move |item| {
        match &item {
            Ok(bytes) => offset += bytes.len() as u64,
            Err(err) => {
                let chunk = offset / crate::media::sealed_blob::CHUNK_BYTES as u64;
                tracing::error!(%err, attachment = %attachment, offset, chunk, "a stored attachment failed mid-stream");
            }
        }
        item
    })
}

fn set_content_length(headers: &mut HeaderMap, len: u64) {
    if let Ok(value) = HeaderValue::from_str(&len.to_string()) {
        headers.insert(header::CONTENT_LENGTH, value);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn a_large_body_streams_in_few_chunks_of_at_most_64_kib() {
        let path = std::env::temp_dir().join(format!("slimm-range-{}", uuid::Uuid::now_v7()));
        tokio::fs::write(&path, vec![7u8; 2 * 1024 * 1024])
            .await
            .unwrap();
        let file = tokio::fs::File::open(&path).await.unwrap();

        let Ok(response) =
            serve_ranged(file, 2 * 1024 * 1024, None, "image/png", "a.png", "t").await
        else {
            panic!("a whole file is servable");
        };
        let sizes: Vec<usize> = response
            .into_body()
            .into_data_stream()
            .map(|chunk| chunk.unwrap().len())
            .collect()
            .await;

        tokio::fs::remove_file(&path).await.unwrap();
        assert!(sizes.len() <= 32, "{} chunks for 2 MiB", sizes.len());
        let largest = sizes.iter().max().copied().unwrap_or(0);
        assert!(
            largest <= 64 * 1024,
            "a slow reader holds {largest} bytes per chunk"
        );
    }
}
