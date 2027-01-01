// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the bot itself changes: reactions, pins and threads.

use axum::Json;
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use serde_json::{Value, json};

use super::{Fake, error};

fn unknown() -> Response {
    error(StatusCode::NOT_FOUND, 10008, "Unknown Message")
}

/// `%F0%9F%91%8D` or `name%3A12`, which the router has decoded; anything else is no emoji.
fn is_emoji(fake: &Fake, emoji: &str) -> bool {
    match emoji.split_once(':') {
        Some((_, id)) => id.parse().is_ok_and(|id| fake.world().emoji.contains(&id)),
        None => {
            !emoji.is_ascii()
                || emoji
                    .bytes()
                    .all(|b| b.is_ascii_digit() || b"#*".contains(&b))
        }
    }
}

fn set(fake: &Fake, (channel, message, emoji): (u64, u64, &str), is_on: bool) -> Response {
    let Some(value) = fake.message(channel, message) else {
        return unknown();
    };
    if !is_emoji(fake, emoji) {
        return error(StatusCode::BAD_REQUEST, 10014, "Unknown Emoji");
    }
    let kinds = value["reactions"].as_array().map_or(0, Vec::len);
    if is_on && kinds >= 20 && fake.reactors(channel, message, emoji).is_empty() {
        return error(
            StatusCode::BAD_REQUEST,
            30010,
            "Maximum number of reactions reached (20)",
        );
    }
    let me = fake.world().people.id(1);
    fake.react((channel, message), me, emoji, is_on);
    StatusCode::NO_CONTENT.into_response()
}

pub async fn react(
    State(fake): State<Fake>,
    Path((channel, message, emoji)): Path<(u64, u64, String)>,
) -> Response {
    set(&fake, (channel, message, &emoji), true)
}

pub async fn unreact(
    State(fake): State<Fake>,
    Path((channel, message, emoji)): Path<(u64, u64, String)>,
) -> Response {
    set(&fake, (channel, message, &emoji), false)
}

pub async fn pin(State(fake): State<Fake>, Path((channel, message)): Path<(u64, u64)>) -> Response {
    set_pin(&fake, (channel, message), true)
}

pub async fn unpin(
    State(fake): State<Fake>,
    Path((channel, message)): Path<(u64, u64)>,
) -> Response {
    set_pin(&fake, (channel, message), false)
}

fn set_pin(fake: &Fake, (channel, message): (u64, u64), is_on: bool) -> Response {
    let Some(value) = fake.message(channel, message) else {
        return unknown();
    };
    if value["pinned"] != is_on {
        fake.set_pin(channel, message, is_on);
    }
    if is_on {
        // Discord writes a line about it in the bot's name.
        let line = json!({ "type": 6, "message_reference": { "type": 0,
            "channel_id": channel.to_string(), "message_id": message.to_string() } });
        fake.post(channel, 1, line);
    }
    StatusCode::NO_CONTENT.into_response()
}

pub async fn thread_on(
    State(fake): State<Fake>,
    Path((channel, message)): Path<(u64, u64)>,
    Json(body): Json<Value>,
) -> Response {
    if fake.message(channel, message).is_none() {
        return unknown();
    }
    if fake.chan(message).is_some() {
        return error(
            StatusCode::BAD_REQUEST,
            160_004,
            "A thread has already been created for this message",
        );
    }
    let name = body["name"].as_str().unwrap_or("");
    if !(1..=100).contains(&name.chars().count()) {
        return error(StatusCode::BAD_REQUEST, 50035, "Invalid Form Body");
    }
    fake.open_thread(channel, Some(message), name);
    announce_thread(&fake, message)
}

pub async fn thread(
    State(fake): State<Fake>,
    Path(channel): Path<u64>,
    Json(body): Json<Value>,
) -> Response {
    let id = fake.open_thread(channel, None, body["name"].as_str().unwrap_or("thread"));
    announce_thread(&fake, id)
}

fn announce_thread(fake: &Fake, id: u64) -> Response {
    let value = super::guild::channel_now(fake, id).unwrap_or_default();
    let mut said = value.clone();
    said["newly_created"] = json!(true);
    fake.tell("THREAD_CREATE", said);
    (StatusCode::CREATED, Json(value)).into_response()
}
