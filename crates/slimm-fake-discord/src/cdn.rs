// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files, behind addresses that stop working after a while.

use std::time::{SystemTime, UNIX_EPOCH};

use axum::Json;
use axum::extract::{Path, Query, State};
use axum::http::{StatusCode, header};
use axum::response::{IntoResponse, Response};
use serde::Deserialize;
use serde_json::{Value, json};

use crate::faults::Plan;
use crate::rest::{Fake, error};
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
    if filename.ends_with(".mp4") {
        let mut bytes = b"\0\0\0\x18ftypisom\0\0\x02\0isomiso2".to_vec();
        bytes.extend(id.to_le_bytes());
        bytes.resize(60_000, 0);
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
    png_of(id, SIDE, SIDE)
}

fn png_of(id: u64, width: u32, height: u32) -> Vec<u8> {
    let mut picture = image::RgbImage::new(width, height);
    for (x, y, pixel) in picture.enumerate_pixels_mut() {
        let roll = mix(&[id, u64::from(x / 6), u64::from(y / 6)]);
        *pixel = image::Rgb([roll as u8, (roll >> 8) as u8, (roll >> 16) as u8]);
    }
    encoded(&picture)
}

/// One that gets a good deal smaller as a JPEG; the same for the same number.
pub fn photo(number: u64) -> Vec<u8> {
    let mut picture = image::RgbImage::new(160, 120);
    for (x, y, pixel) in picture.enumerate_pixels_mut() {
        let noise = mix(&[number, u64::from(x), u64::from(y)]) as u8 >> 3;
        *pixel = image::Rgb([x as u8, y as u8, number as u8].map(|it| it.saturating_add(noise)));
    }
    encoded(&picture)
}

fn encoded(picture: &image::RgbImage) -> Vec<u8> {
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
    if let Some(bytes) = fake.upload(id) {
        return ([(header::CONTENT_TYPE, "application/octet-stream")], bytes).into_response();
    }
    let photos = fake.faults().read(|plan| plan.photos);
    let bytes = match photos > 0 && filename.ends_with(".png") {
        true => photo(id % photos),
        false => file_bytes(id, &filename),
    };
    let bytes = fake.faults().sized(id, bytes);
    ([(header::CONTENT_TYPE, "application/octet-stream")], bytes).into_response()
}

/// Discord takes no longer list.
const FRESH_AT_ONCE: usize = 50;

/// New signatures for addresses that ran out, of any server.
pub async fn fresh_addresses(State(fake): State<Fake>, Json(asked): Json<Value>) -> Response {
    let (is_shut, odd) = fake
        .faults()
        .read(|plan| (plan.no_fresh_addresses, plan.odd_addresses.clone()));
    if is_shut {
        return error(StatusCode::FORBIDDEN, 0, "not here");
    }
    let failure = fake.faults().read(|plan| plan.fresh_addresses_fail);
    if let Some(status) = StatusCode::from_u16(failure).ok().filter(|_| failure > 0) {
        return error(status, 0, "not today");
    }
    let fresh = |old: &Value| {
        let place = old.as_str()?.split('?').next()?;
        let (_, path) = place.split_once("/attachments/")?;
        let id = path.split('/').nth(1)?.parse::<u64>().ok()?;
        let new = signed(fake.base(), &format!("attachments/{path}"));
        (!odd.contains(&id)).then(|| json!({ "original": old, "refreshed": new }))
    };
    let asked = asked["attachment_urls"].as_array();
    let asked = asked.filter(|asked| (1..=FRESH_AT_ONCE).contains(&asked.len()));
    let fresh = asked.and_then(|asked| asked.iter().map(fresh).collect::<Option<Vec<Value>>>());
    match fresh {
        Some(fresh) => Json(json!({ "refreshed_urls": fresh })).into_response(),
        None => error(StatusCode::BAD_REQUEST, 50035, "Invalid Form Body"),
    }
}

/// Avatars, icons, emoji and stickers: open addresses that never expire.
pub async fn picture(
    State(fake): State<Fake>,
    Path((kind, name)): Path<(String, String)>,
    Query(asked): Query<Size>,
) -> Response {
    // Discord keeps the stickers that are gifs in the other place alone.
    if kind == "stickers" && name.ends_with(".gif") {
        fake.faults().saw_picture(format!("{kind}/{name}"));
        return StatusCode::NOT_FOUND.into_response();
    }
    let answer = picture_named(&fake, (&kind, &name), asked.size.is_some());
    fake.faults().picture_turn().await;
    answer
}

/// What the other place serves: the stickers that are gifs.
pub async fn gif_sticker(State(fake): State<Fake>, Path(name): Path<String>) -> Response {
    picture_named(&fake, ("media/stickers", &name), false)
}

pub async fn picture_of(
    State(fake): State<Fake>,
    Path((kind, id, name)): Path<(String, String, String)>,
    Query(size): Query<Size>,
) -> Response {
    match (kind.as_str(), id.parse()) {
        ("banners", Ok(id)) => banner(&fake, id, size.size.unwrap_or(128)).await,
        ("external", Ok(id)) => {
            if let Some(failure) = fake.faults().gif_failure(id).await {
                return failure;
            }
            fake.count_file();
            let bytes = file_bytes(id, &name);
            fake.faults().sized(id, bytes).into_response()
        }
        ("external", Err(_)) => StatusCode::NOT_FOUND.into_response(),
        _ => picture_named(&fake, (&kind, &id), false),
    }
}

#[derive(Deserialize)]
pub struct Size {
    size: Option<u32>,
}

/// As wide as was asked for, so that a test sees what size that was.
async fn banner(fake: &Fake, guild: u64, width: u32) -> Response {
    fake.faults().count_banner();
    if fake.faults().read(|plan| plan.hang_banner) {
        std::future::pending::<()>().await;
    }
    while fake.faults().read(|plan| plan.hold_banner) {
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    let bytes = match fake.faults().read(|plan| plan.broken_banner) {
        true => b"no picture".to_vec(),
        false => png_of(guild, width.min(4096), width.min(4096) / 4),
    };
    ([(header::CONTENT_TYPE, "image/png")], bytes).into_response()
}

/// What Discord shows for a link to a gif, played from its copy of the video. One with a word
/// for a number is not there.
pub fn gif_embed(base: &str, link: &str, video: (&str, &str)) -> Value {
    let at = |id: &str| format!("{base}/cdn/external/{id}/gif.mp4");
    json!({
        "type": "gifv", "url": link, "provider": { "name": "Gifs" },
        "thumbnail": { "url": "https://gifs.example/still.png", "width": 498, "height": 280 },
        "video": { "url": at(video.1), "proxy_url": at(video.0), "width": 498, "height": 280 },
    })
}

/// The picture somebody has in one server; a hash that is no number has none.
pub async fn member_picture(
    State(fake): State<Fake>,
    Path((_guild, _user, hash)): Path<(u64, u64, String)>,
) -> Response {
    picture_named(&fake, ("avatars", &hash), false)
}

fn picture_named(fake: &Fake, (kind, name): (&str, &str), is_sized: bool) -> Response {
    fake.faults().saw_picture(format!("{kind}/{name}"));
    if let Some(refusal) = fake.faults().picture_refusal() {
        return refusal;
    }
    if let Some(wait) = fake.faults().picture_rest() {
        let wait = [(header::RETRY_AFTER, wait.to_string())];
        return (StatusCode::TOO_MANY_REQUESTS, wait).into_response();
    }
    if fake.faults().read(|plan| plan.error_pictures) {
        return StatusCode::INTERNAL_SERVER_ERROR.into_response();
    }
    let id = name.split('.').next().and_then(|id| id.parse().ok());
    let Some(id) = id.filter(|id| !fake.faults().file_is_gone(*id)) else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let is_broken = |plan: &Plan| name.ends_with(".webp") && plan.broken_webp.contains(&id);
    if fake.faults().read(is_broken) || fake.faults().fails_now(id) {
        return StatusCode::INTERNAL_SERVER_ERROR.into_response();
    }
    let (is_gone, is_still, odd) = fake.faults().read(|plan| {
        let is_big = !is_sized && plan.big_pictures.contains(&id);
        let odd = plan.odd_pictures.get(&id).filter(|_| !is_sized).cloned();
        let is_still = plan.still_pictures.contains(&id)
            || plan.no_gif.contains(&id) && name.ends_with(".gif");
        let odd = if is_big { Some(vec![0; 2 << 20]) } else { odd };
        (plan.gone_pictures.contains(&id), is_still, odd)
    });
    if is_gone {
        return StatusCode::NOT_FOUND.into_response();
    }
    let (kind, own) = match name.rsplit('.').next() {
        _ if kind == "soundboard-sounds" => ("audio/mpeg", mp3(id)),
        Some("gif" | "webp") if is_still => {
            return StatusCode::UNSUPPORTED_MEDIA_TYPE.into_response();
        }
        Some("gif") => ("image/gif", gif(id)),
        Some("webp") => ("image/webp", moving_webp(id)),
        _ => ("image/png", png(id)),
    };
    ([(header::CONTENT_TYPE, kind)], odd.unwrap_or(own)).into_response()
}

/// A second and a bit of nothing: whole frames of 128 kbit, told apart by the number in them.
fn mp3(id: u64) -> Vec<u8> {
    let mut frame = vec![0xFF, 0xFB, 0x90, 0x00];
    frame.extend(id.to_be_bytes().map(|byte| byte & 0x7F));
    frame.resize(417, 0);
    frame.repeat(40)
}

/// One pixel in two frames, on a ground coloured by its number.
fn moving_webp(id: u64) -> Vec<u8> {
    const PIXEL: &[u8] = b"VP8L\x0d\0\0\0\x2f\0\0\0\x10\x07\x10\x11\x11\x88\x88\xfe\x07\0";
    let chunk = |name: &[u8], body: &[u8]| {
        let mut chunk = name.to_vec();
        chunk.extend((body.len() as u32).to_le_bytes());
        chunk.extend(body);
        chunk
    };
    let mut body = b"WEBP".to_vec();
    body.extend(chunk(b"VP8X", &[2, 0, 0, 0, 0, 0, 0, 0, 0, 0]));
    body.extend(chunk(b"ANIM", &id.to_le_bytes()[..6]));
    let mut frame = vec![0; 12];
    frame.extend([100, 0, 0, 0]);
    frame.extend(PIXEL);
    for _ in 0..2 {
        body.extend(chunk(b"ANMF", &frame));
    }
    chunk(b"RIFF", &body)
}

/// One pixel, coloured by its number.
fn gif(id: u64) -> Vec<u8> {
    let color = id.to_le_bytes();
    let mut bytes = b"GIF89a\x01\0\x01\0\x80\0\0".to_vec();
    bytes.extend(&color[..6]);
    bytes.extend(b",\0\0\0\0\x01\0\x01\0\0\x02\x02D\x01\0;");
    bytes
}
