// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Knobs for the standalone program; tests in Rust use [`Fake`] directly.

use axum::Json;
use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use serde_json::{Value, json};

use super::Fake;
use super::guild::channel_json;
use crate::faults::Plan;
use crate::world::Chan;

pub async fn faults(State(fake): State<Fake>, Json(plan): Json<Plan>) -> Json<Value> {
    fake.faults().set(plan);
    Json(json!({ "ok": true }))
}

pub async fn asked(State(fake): State<Fake>) -> Json<Value> {
    Json(json!({ "routes": fake.asked(), "files": fake.files_served() }))
}

#[derive(serde::Deserialize)]
pub struct Agree {
    code: String,
}

/// Plays the owner: types the command with a code, then presses the button.
pub async fn agree(State(fake): State<Fake>, Query(agree): Query<Agree>) -> Json<Value> {
    let owner = fake.owner();
    let asked = fake
        .command(owner, "start", Some(&agree.code))
        .await
        .unwrap_or_default();
    let button = asked["data"]["components"][0]["components"][0]["custom_id"].as_str();
    let Some(button) = button else {
        return Json(asked);
    };
    Json(fake.press(owner, button).await.unwrap_or_default())
}

#[derive(serde::Deserialize)]
pub struct Nothing {
    answers: u64,
    times: u64,
}

/// See [`Fake::answer_nothing`]; the largest channel is taken.
pub async fn answer_nothing(State(fake): State<Fake>, Query(q): Query<Nothing>) -> Json<Value> {
    let largest = fake.world().channels.iter().max_by_key(|chan| chan.size);
    let largest = largest.map_or(0, |chan| chan.id);
    fake.answer_nothing(largest, q.answers, q.times);
    Json(json!({ "channel": largest }))
}

/// Which server a channel is of, for a front that has several; `0` asks for the server alone.
pub async fn whose(State(fake): State<Fake>, Path(channel): Path<u64>) -> Response {
    let guild = fake.world().guild.to_string();
    if channel == 0 {
        return Json(json!({ "guild_id": guild, "owner_id": fake.owner().to_string() }))
            .into_response();
    }
    let Some(chan) = fake.chan(channel) else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let mut value = channel_json(fake.world(), &chan);
    let parent = chan.parent.and_then(|id| fake.chan(id));
    let is_shut = |chan: &Chan| {
        let value = channel_json(fake.world(), chan);
        let rules = value["permission_overwrites"].as_array().cloned();
        let shuts = |rule: &Value| rule["id"] == guild.as_str() && rule["deny"] == "1024";
        rules.unwrap_or_default().iter().any(shuts)
    };
    let above = parent.filter(|_| chan.is_thread());
    value["shut"] = json!(is_shut(&chan) || above.is_some_and(|chan| is_shut(&chan)));
    Json(value).into_response()
}

/// Id and name of every channel and thread with messages, for a comparison at the end.
pub async fn everything(State(fake): State<Fake>) -> Json<Vec<(u64, String)>> {
    let chans = fake.world().channels.iter();
    let read = chans.filter(|c| !matches!(c.kind, 4 | 14 | 15 | 16));
    Json(read.map(|c| (c.id, c.name.clone())).collect())
}

/// Lets people go on: all over the server some old messages are deleted, some say something
/// else, some have other reactions, and here and there somebody writes. Always the same ones.
pub async fn go_on(State(fake): State<Fake>) -> Json<Value> {
    let (mut deleted, mut edited, mut reacted, mut written) = (0, 0, 0, 0);
    let world = fake.world();
    for (at, chan) in world.channels.iter().enumerate() {
        for (n, id) in world.ids(chan).enumerate() {
            match n % 101 {
                7 => {
                    fake.delete(chan.id, id);
                    deleted += 1;
                }
                19 => {
                    fake.rewrite(id, json!({ "content": format!("said otherwise {n}") }));
                    edited += 1;
                }
                31 => {
                    let thumb = json!({ "emoji": { "id": null, "name": "\u{1F44D}" }, "count": n });
                    fake.change(id, json!({ "reactions": [thumb] }));
                    reacted += 1;
                }
                _ => {}
            }
        }
        if matches!(chan.kind, 4 | 14 | 15 | 16) || chan.archived || at % 3 != 0 {
            continue;
        }
        for n in 0..5 {
            fake.say(chan.id, 4 + n, &format!("written since {n}"));
            written += 1;
        }
    }
    Json(json!({ "deleted": deleted, "edited": edited, "reacted": reacted, "written": written }))
}
