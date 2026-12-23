// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files, behind addresses that stop working after a while.

use std::time::{SystemTime, UNIX_EPOCH};

use axum::extract::{Path, Query, State};
use axum::http::{StatusCode, header};
use axum::response::{IntoResponse, Response};
use serde::Deserialize;

use crate::rest::Fake;
use crate::seed::mix;

/// Width and height of every made-up picture.
pub const SIDE: u32 = 24;
/// Discord signs for about a day; `Fake::link_seconds` shortens it for tests.
pub const LINK_SECONDS: u64 = 86_400;

pub fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

/// `base` carries the lifetime after a `|`, so the pure generators need no state.
pub fn signed(base: &str, path: &str) -> String {
    let (host, seconds) = base.split_once('|').unwrap_or((base, "86400"));
    let expires = now_secs() + seconds.parse().unwrap_or(LINK_SECONDS);
    format!(
        "{host}/cdn/{path}?ex={expires:x}&is=0&hm={:016x}&",
        mark(path, expires)
    )
}

fn mark(path: &str, expires: u64) -> u64 {
    let mut parts = vec![expires];
    parts.extend(path.bytes().map(u64::from));
    mix(&parts)
}

pub fn escape(name: &str) -> String {
    let mut out = String::new();
    for byte in name.bytes() {
        match byte {
            b'a'..=b'z' | b'A'..=b'Z' | b'0'..=b'9' | b'.' | b'-' | b'_' => out.push(byte as char),
            _ => out.push_str(&format!("%{byte:02X}")),
        }
    }
    out
}

/// The bytes behind an id; the same for the same id.
pub fn file_bytes(id: u64, filename: &str) -> Vec<u8> {
    if filename.ends_with(".png") {
        return png(id);
    }
    if filename.ends_with(".ogg") {
        let mut bytes = b"OggS\0\x02".to_vec();
        bytes.extend(id.to_le_bytes());
        bytes.extend([0u8; 14]);
        bytes.extend(b"\x01\x13OpusHead\x01\x01");
        return bytes;
    }
    if filename.ends_with(".exe") {
        let mut bytes = b"MZ\x90\0\x03\0\0\0".to_vec();
        bytes.extend(id.to_le_bytes());
        bytes.resize(600, 0);
        return bytes;
    }
    format!("file {id}\n")
        .repeat(1 + (id % 50) as usize)
        .into_bytes()
}

fn png(id: u64) -> Vec<u8> {
    let mut picture = image::RgbImage::new(SIDE, SIDE);
    for (x, y, pixel) in picture.enumerate_pixels_mut() {
        let roll = mix(&[id, u64::from(x / 6), u64::from(y / 6)]);
        *pixel = image::Rgb([roll as u8, (roll >> 8) as u8, (roll >> 16) as u8]);
    }
    let mut out = std::io::Cursor::new(Vec::new());
    picture
        .write_to(&mut out, image::ImageFormat::Png)
        .expect("a picture in memory encodes");
    out.into_inner()
}

#[derive(Deserialize)]
pub struct Signature {
    ex: Option<String>,
    hm: Option<String>,
}

pub async fn attachment(
    State(fake): State<Fake>,
    Path((channel, id, filename)): Path<(u64, u64, String)>,
    Query(signature): Query<Signature>,
) -> Response {
    let path = format!("attachments/{channel}/{id}/{}", escape(&filename));
    let expires = signature
        .ex
        .and_then(|ex| u64::from_str_radix(&ex, 16).ok());
    let good = expires.is_some_and(|at| {
        at > now_secs() && signature.hm.as_deref() == Some(&format!("{:016x}", mark(&path, at)))
    });
    fake.count_file();
    if !good || fake.faults().file_is_gone(id) {
        return (
            StatusCode::NOT_FOUND,
            "This content is no longer available.",
        )
            .into_response();
    }
    let _turn = match fake.faults().file_turn().await {
        Ok(turn) => turn,
        Err(refusal) => return *refusal,
    };
    if let Some(answer) = fake.faults().next_failure() {
        return answer;
    }
    let bytes = file_bytes(id, &filename);
    ([(header::CONTENT_TYPE, "application/octet-stream")], bytes).into_response()
}

/// Avatars, icons, emoji and stickers: open addresses that never expire.
pub async fn picture(
    State(fake): State<Fake>,
    Path((_kind, name)): Path<(String, String)>,
) -> Response {
    picture_named(&fake, &name)
}

pub async fn picture_of(
    State(fake): State<Fake>,
    Path((_kind, id, _hash)): Path<(String, String, String)>,
) -> Response {
    picture_named(&fake, &id)
}

fn picture_named(fake: &Fake, name: &str) -> Response {
    let wait = fake.faults().read(|plan| plan.no_pictures_for);
    if wait > 0 {
        let wait = [(header::RETRY_AFTER, wait.to_string())];
        return (StatusCode::TOO_MANY_REQUESTS, wait).into_response();
    }
    let id = name.split('.').next().and_then(|id| id.parse().ok());
    let Some(id) = id else {
        return StatusCode::NOT_FOUND.into_response();
    };
    ([(header::CONTENT_TYPE, "image/png")], png(id)).into_response()
}
