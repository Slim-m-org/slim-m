// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What Slack's links lead to: a file of any size and pictures. A link without its key leads to
//! a page to sign in on, as at Slack.

use std::io::Cursor;

use axum::Router;
use axum::extract::Path;
use axum::http::{StatusCode, Uri, header};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use image::{ImageFormat, RgbImage};

/// The bytes behind a file's id.
pub fn bytes_of(id: &str) -> Vec<u8> {
    format!("made-up file {id}\n").repeat(20).into_bytes()
}

pub fn picture() -> Vec<u8> {
    let mut png = Cursor::new(Vec::new());
    let drawn = RgbImage::from_pixel(64, 64, image::Rgb([90, 140, 200]));
    drawn
        .write_to(&mut png, ImageFormat::Png)
        .expect("a vector takes everything");
    png.into_inner()
}

/// The header of a video from a phone: 1920 by 1080 lying down, to be turned by a quarter.
pub fn video() -> Vec<u8> {
    let part = |kind: &[u8; 4], content: &[u8]| {
        let size = (content.len() as u32 + 8).to_be_bytes();
        [&size, &kind[..], content].concat()
    };
    let numbers = |all: &[u32]| {
        all.iter()
            .flat_map(|n| n.to_be_bytes())
            .collect::<Vec<u8>>()
    };
    let turn = numbers(&[0, 1 << 16, 0, u32::MAX << 16, 0, 0, 0, 0, 1 << 30]);
    let place = numbers(&[1920 << 16, 1080 << 16]);
    let place = [numbers(&[1]), vec![0; 36], turn, place].concat();
    let mut entry = vec![0; 78];
    entry[24..28].copy_from_slice(&numbers(&[1920 << 16 | 1080]));
    let samples = [numbers(&[0, 1]), part(b"avc1", &entry)].concat();
    let samples = part(b"minf", &part(b"stbl", &part(b"stsd", &samples)));
    let kind = part(b"hdlr", &[&[0; 8], &b"vide"[..], &[0; 13]].concat());
    let track = [
        part(b"tkhd", &place),
        part(b"mdia", &[kind, samples].concat()),
    ];
    let movie = part(b"moov", &part(b"trak", &track.concat()));
    [part(b"ftyp", b"isom\0\0\x02\0isom"), movie].concat()
}

async fn file(Path((id, name)): Path<(String, String)>, uri: Uri) -> Response {
    let is_let_in = |query: &str| query.contains("t=xoxe-") && !query.contains("expired");
    if !uri.query().is_some_and(is_let_in) {
        return (
            [(header::CONTENT_TYPE, "text/html")],
            "<title>Sign in</title>",
        )
            .into_response();
    }
    match name.rsplit('.').next() {
        _ if id.contains("GONE") => StatusCode::NOT_FOUND.into_response(),
        Some("png") => ([(header::CONTENT_TYPE, "image/png")], picture()).into_response(),
        Some("mp4") => ([(header::CONTENT_TYPE, "video/mp4")], video()).into_response(),
        _ => ([(header::CONTENT_TYPE, "text/plain")], bytes_of(&id)).into_response(),
    }
}

pub fn routes() -> Router {
    Router::new()
        .route("/files-pri/{id}/{name}", get(file))
        .route(
            "/faces/{name}",
            get(async || ([(header::CONTENT_TYPE, "image/png")], picture())),
        )
}

/// Serves them on a free port of this machine and says where.
pub async fn serve() -> std::io::Result<String> {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
    let address = format!("http://{}", listener.local_addr()?);
    tokio::spawn(async move { axum::serve(listener, routes()).await });
    Ok(address)
}
