// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The server itself: channels, people, bans, threads and the lists that
//! slim-m only keeps.

use axum::Json;
use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use serde::Deserialize;
use serde_json::{Value, json};

pub use super::shapes::{channel_json, guild_json};
use super::{Fake, error};
use crate::seed::{from_iso, iso, ms_of};
use crate::world::Chan;

pub async fn me(State(fake): State<Fake>) -> Json<Value> {
    let mut user = fake.world().people.user(1);
    user["username"] = json!("mover");
    Json(user)
}

/// Both privileged intents on, for a bot in fewer than a hundred servers.
pub async fn application(State(fake): State<Fake>) -> Json<Value> {
    let bot = match fake.faults().read(|plan| plan.is_other_bot) {
        true => 2,
        false => 1,
    };
    let id = fake.world().people.id(bot).to_string();
    let content = match fake.faults().read(|plan| plan.no_content) {
        true => 0,
        false => 1 << 19,
    };
    Json(json!({ "id": id, "name": "mover", "flags": (1 << 15) | content, "bot_public": false }))
}

pub fn gateway_url(fake: &Fake) -> String {
    let base = fake.base().split('|').next().unwrap_or("");
    format!("{}/gateway", base.replacen("http", "ws", 1))
}

pub async fn gateway(State(fake): State<Fake>) -> Json<Value> {
    Json(json!({ "url": gateway_url(&fake), "shards": 1,
        "session_start_limit": { "total": 1000, "remaining": 999, "reset_after": 14_400_000, "max_concurrency": 1 } }))
}

/// Refuses when the server is not this one, or the bot was thrown out.
fn is_ours(fake: &Fake, guild: u64) -> Result<(), Box<Response>> {
    if guild == fake.world().guild && !fake.is_removed() {
        return Ok(());
    }
    Err(Box::new(error(
        StatusCode::NOT_FOUND,
        10004,
        "Unknown Guild",
    )))
}

/// The server with its roles as they are now.
pub(super) fn guild_now(fake: &Fake) -> Value {
    let mut value = guild_json(fake.world());
    value["owner_id"] = json!(fake.owner().to_string());
    if let Some(banner) = fake.faults().read(|plan| plan.banner.clone()) {
        value["banner"] = json!(banner);
    }
    fake.change_guild(&mut value);
    value
}

pub async fn guild(State(fake): State<Fake>, Path(guild): Path<u64>) -> Response {
    if let Err(refusal) = is_ours(&fake, guild) {
        return *refusal;
    }
    Json(guild_now(&fake)).into_response()
}

/// A channel or thread as it is now.
pub(super) fn channel_now(fake: &Fake, id: u64) -> Option<Value> {
    let mut opened = fake.opened().into_iter();
    if let Some(thread) = opened.find(|(chan, ..)| chan.id == id) {
        return Some(thread.2);
    }
    Some(now(fake, &*fake.chan(id)?))
}

/// A channel with what was said in it since the world was made.
fn now(fake: &Fake, chan: &Chan) -> Value {
    let mut value = channel_json(fake.world(), chan);
    if let Some(last) = fake.added(chan.id).last() {
        value["last_message_id"] = json!(last.id.to_string());
    }
    fake.change_channel(&mut value, chan.id);
    value
}

pub async fn channels(State(fake): State<Fake>, Path(guild): Path<u64>) -> Response {
    if let Err(refusal) = is_ours(&fake, guild) {
        return *refusal;
    }
    let world = fake.world();
    let own = world.channels.iter().filter(|c| !c.is_thread());
    let own = own.filter(|c| fake.chan(c.id).is_some());
    let mut list: Vec<Value> = own.map(|c| now(&fake, c)).collect();
    list.extend(fake.made_channels().iter().map(|c| now(&fake, c)));
    Json(list).into_response()
}

#[derive(Deserialize)]
pub struct Page {
    limit: Option<usize>,
    after: Option<u64>,
}

pub async fn members(
    State(fake): State<Fake>,
    Path(guild): Path<u64>,
    Query(page): Query<Page>,
) -> Response {
    if let Err(refusal) = is_ours(&fake, guild) {
        return *refusal;
    }
    let world = fake.world();
    let list: Vec<Value> = (0..world.people.count)
        .filter(|n| !world.people.has_left(*n) && world.people.id(*n) > page.after.unwrap_or(0))
        .take(page.limit.unwrap_or(1).min(1000))
        .map(|n| {
            let mut member = world.people.member(n, &world.roles);
            fake.change_member(&mut member, world.people.id(n));
            member
        })
        .collect();
    Json(list).into_response()
}

pub async fn member(State(fake): State<Fake>, Path((guild, user)): Path<(u64, u64)>) -> Response {
    if let Err(refusal) = is_ours(&fake, guild) {
        return *refusal;
    }
    let world = fake.world();
    let found = (0..world.people.count).find(|n| world.people.id(*n) == user);
    let Some(n) = found.filter(|n| !fake.is_away(*n)) else {
        return error(StatusCode::NOT_FOUND, 10007, "Unknown Member");
    };
    let mut member = world.people.member(n, &world.roles);
    fake.change_member(&mut member, user);
    Json(member).into_response()
}

pub async fn bans(
    State(fake): State<Fake>,
    Path(guild): Path<u64>,
    Query(page): Query<Page>,
) -> Response {
    if let Err(refusal) = is_ours(&fake, guild) {
        return *refusal;
    }
    if fake.faults().read(|plan| plan.no_bans) {
        return error(StatusCode::FORBIDDEN, 50013, "Missing Permissions");
    }
    let people = &fake.world().people;
    let list: Vec<Value> = (0..people.count)
        .filter(|n| fake.is_banned(*n) && people.id(*n) > page.after.unwrap_or(0))
        .take(page.limit.unwrap_or(1000).min(1000))
        .map(|n| json!({ "reason": if n % 2 == 0 { None } else { Some("spam") }, "user": people.user(n) }))
        .collect();
    Json(list).into_response()
}

pub async fn thread_members(
    State(fake): State<Fake>,
    Path(thread): Path<u64>,
    Query(page): Query<Page>,
) -> Response {
    let known = fake.chan(thread);
    let Some(_) = known.filter(|chan| chan.is_thread() && !fake.is_removed_channel(chan)) else {
        return error(StatusCode::NOT_FOUND, 10003, "Unknown Channel");
    };
    if fake.faults().read(|plan| plan.no_member_lists) {
        return error(StatusCode::FORBIDDEN, 50001, "Missing Access");
    }
    let list: Vec<Value> = fake
        .thread_members(thread)
        .into_iter()
        .filter(|id| *id > page.after.unwrap_or(0))
        .take(page.limit.unwrap_or(100).min(100))
        .map(|id| {
            json!({ "id": thread.to_string(), "user_id": id.to_string(), "flags": 0,
                "join_timestamp": iso(ms_of(thread) + 1000) })
        })
        .collect();
    Json(list).into_response()
}

/// Things slim-m has no place for, one of each.
pub async fn other_list(
    State(fake): State<Fake>,
    Path((guild, list)): Path<(u64, String)>,
) -> Response {
    if let Err(refusal) = is_ours(&fake, guild) {
        return *refusal;
    }
    if let Some(changed) = fake.guild_list(&list) {
        return Json(changed).into_response();
    }
    let world = fake.world();
    let answer = match list.as_str() {
        "scheduled-events" => {
            json!([{ "id": "21", "name": "Movie night", "description": "bring snacks" }])
        }
        "soundboard-sounds" => {
            json!({ "items": [{ "sound_id": "22", "name": "airhorn", "volume": 1.0 }] })
        }
        "webhooks" => {
            json!([{ "id": world.people.webhook_id(0).to_string(), "type": 1, "name": "Deploys",
            "token": "never-store-this", "channel_id": world.channels[6].id.to_string() }])
        }
        "invites" => json!([{ "code": "madeup", "uses": 4 }]),
        "onboarding" => json!({ "enabled": false, "prompts": [] }),
        "welcome-screen" => json!({ "description": "Hello", "welcome_channels": [] }),
        _ => return error(StatusCode::NOT_FOUND, 0, "404: Not Found"),
    };
    Json(answer).into_response()
}

pub async fn active_threads(State(fake): State<Fake>, Path(guild): Path<u64>) -> Response {
    if let Err(refusal) = is_ours(&fake, guild) {
        return *refusal;
    }
    let world = fake.world();
    let open = world
        .threads()
        .filter(|t| !t.archived && !fake.is_removed_channel(t));
    let mut list: Vec<Value> = open.map(|t| now(&fake, t)).collect();
    let opened = fake.opened().into_iter();
    let opened = opened.filter(|t| t.1.is_none() && !fake.is_removed_channel(&t.0));
    list.extend(opened.map(|t| t.2));
    Json(json!({ "threads": list, "members": [] })).into_response()
}

#[derive(Deserialize)]
pub struct Archive {
    before: Option<String>,
    limit: Option<usize>,
}

pub async fn archived_threads(
    State(fake): State<Fake>,
    Path((channel, which)): Path<(u64, String)>,
    Query(page): Query<Archive>,
) -> Response {
    let world = fake.world();
    let is_blind = fake.chan(channel).is_some_and(|chan| fake.is_blind(&chan));
    if is_blind || fake.faults().read(|plan| plan.forbidden.contains(&channel)) {
        return error(StatusCode::FORBIDDEN, 50001, "Missing Access");
    }
    let before = page
        .before
        .as_deref()
        .and_then(from_iso)
        .unwrap_or(u64::MAX);
    let private = which == "private";
    let mut found: Vec<(u64, Value)> = world
        .threads()
        .filter(|t| !fake.is_removed_channel(t))
        .filter(|t| t.archived && t.parent == Some(channel) && (t.kind == 12) == private)
        .map(|t| (super::shapes::archived_at(world, t), t))
        .filter(|(at, _)| *at < before)
        .map(|(at, t)| (at, now(&fake, t)))
        .collect();
    let opened = fake.opened().into_iter();
    found.extend(opened.filter_map(|(chan, archived, value)| {
        let at = archived.filter(|at| *at < before)?;
        (chan.parent == Some(channel) && (chan.kind == 12) == private).then_some((at, value))
    }));
    found.sort_by_key(|(at, _)| std::cmp::Reverse(*at));
    let limit = page.limit.unwrap_or(50).min(100);
    let more = found.len() > limit;
    let list: Vec<Value> = found.into_iter().take(limit).map(|(_, t)| t).collect();
    Json(json!({ "threads": list, "members": [], "has_more": more })).into_response()
}
