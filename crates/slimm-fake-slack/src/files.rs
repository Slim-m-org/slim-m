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
