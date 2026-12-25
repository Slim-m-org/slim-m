// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Messages, pins, reactors and the count that searching gives.

use std::borrow::Cow;
use std::time::Duration;

use axum::Json;
use axum::extract::{Path, Query, RawQuery, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use serde::Deserialize;
use serde_json::{Value, json};

use super::{Fake, error};
use crate::faults::Plan;
use crate::messages::{is_pinned, message as build};
use crate::seed::{from_iso, iso, ms_of};
use crate::world::Chan;

#[derive(Deserialize)]
pub struct Page {
    limit: Option<usize>,
    before: Option<u64>,
    after: Option<u64>,
}

fn missing_access() -> Response {
    error(StatusCode::FORBIDDEN, 50001, "Missing Access")
}

fn readable(fake: &Fake, channel: u64) -> Result<Cow<'_, Chan>, Box<Response>> {
    let known = fake.chan(channel);
    let Some(chan) = known.filter(|chan| !fake.is_removed_channel(chan)) else {
        return Err(Box::new(error(
            StatusCode::NOT_FOUND,
            10003,
            "Unknown Channel",
        )));
    };
    let shut = chan
        .parent
        .is_some_and(|p| fake.faults().read(|plan| plan.forbidden.contains(&p)));
    if shut || fake.faults().read(|plan| plan.forbidden.contains(&channel)) {
        return Err(Box::new(missing_access()));
    }
    if matches!(chan.kind, 4 | 14 | 15 | 16) {
        return Err(Box::new(error(
            StatusCode::BAD_REQUEST,
            50008,
            "Cannot send messages in a non-text channel",
        )));
    }
    Ok(chan)
}

/// Newest first in every case, as Discord answers.
pub async fn messages(
    State(fake): State<Fake>,
    Path(channel): Path<u64>,
    Query(page): Query<Page>,
) -> Response {
    let chan = match readable(&fake, channel) {
        Ok(chan) => chan,
        Err(refusal) => return *refusal,
    };
    fake.a_page_was_asked(channel);
    // Without the right to read history the answer is a list with nothing in it.
    if fake.is_blind(&chan) || fake.answers_nothing(channel) {
        return Json(json!([])).into_response();
    }
    let limit = page.limit.unwrap_or(50);
    if !(1..=100).contains(&limit) {
        return error(StatusCode::BAD_REQUEST, 50035, "Invalid Form Body");
    }
    let found = match page.after {
        Some(after) => newer(&fake, &chan, after, limit),
        None => older(&fake, &chan, page.before.unwrap_or(u64::MAX >> 1), limit),
    };
    let found: Vec<Value> = found.into_iter().map(|m| fake.as_it_is_now(m)).collect();
    Json(found).into_response()
}

fn older(fake: &Fake, chan: &Chan, before: u64, limit: usize) -> Vec<Value> {
    let world = fake.world();
    let mut found: Vec<Value> = fake
        .added(chan.id)
        .into_iter()
        .rev()
        .filter(|a| a.id < before && !fake.is_deleted(a.id))
        .take(limit)
        .map(|a| a.value)
        .collect();
    let mut slot = world.slot_below(chan, before);
    while let Some(n) = slot.filter(|_| found.len() < limit) {
        if !world.is_deleted(chan, n) && !fake.is_deleted(world.id_at(chan, n)) {
            found.push(build(world, fake.base(), chan, n));
        }
        slot = n.checked_sub(1);
    }
    found
}

fn newer(fake: &Fake, chan: &Chan, after: u64, limit: usize) -> Vec<Value> {
    let world = fake.world();
    let first = world
        .slot_below(chan, after.saturating_add(1))
        .map_or(0, |n| n + 1);
    let mut found: Vec<Value> = (first..chan.size)
        .filter(|n| !world.is_deleted(chan, *n) && !fake.is_deleted(world.id_at(chan, *n)))
        .take(limit)
        .map(|n| build(world, fake.base(), chan, n))
        .collect();
    let room = limit - found.len();
    let live = fake.added(chan.id).into_iter();
    found.extend(
        live.filter(|a| a.id > after && !fake.is_deleted(a.id))
            .take(room)
            .map(|a| a.value),
    );
    found.reverse();
    found
}

impl Fake {
    /// A message as a reader gets it.
    pub fn message_now(&self, channel: u64, id: u64) -> Option<Value> {
        let chan = self.chan(channel)?;
        find(self, &chan, id)
    }
}

fn find(fake: &Fake, chan: &Chan, id: u64) -> Option<Value> {
    if fake.is_deleted(id) {
        return None;
    }
    if let Some(added) = fake.added(chan.id).into_iter().find(|a| a.id == id) {
        return Some(fake.as_it_is_now(added.value));
    }
    let world = fake.world();
    let n = world.slot_below(chan, id + 1)?;
    (world.id_at(chan, n) == id && !world.is_deleted(chan, n))
        .then(|| fake.as_it_is_now(build(world, fake.base(), chan, n)))
}

pub async fn message(State(fake): State<Fake>, Path((channel, id)): Path<(u64, u64)>) -> Response {
    let chan = match readable(&fake, channel) {
        Ok(chan) => chan,
        Err(refusal) => return *refusal,
    };
    if fake.is_blind(&chan) {
        return missing_access();
    }
    find(&fake, &chan, id).map_or_else(
        || error(StatusCode::NOT_FOUND, 10008, "Unknown Message"),
        |value| Json(value).into_response(),
    )
}

#[derive(Deserialize)]
pub struct PinPage {
    before: Option<String>,
    limit: Option<usize>,
}

/// A pin's time is the message's own plus an hour.
pub async fn pins(
    State(fake): State<Fake>,
    Path(channel): Path<u64>,
    Query(page): Query<PinPage>,
) -> Response {
    let chan = match readable(&fake, channel) {
        Ok(chan) => chan,
        Err(refusal) => return *refusal,
    };
    let before = page
        .before
        .as_deref()
        .and_then(from_iso)
        .unwrap_or(u64::MAX);
    let limit = page.limit.unwrap_or(50).min(50);
    let world = fake.world();
    let chan = &*chan;
    let mut items: Vec<Value> = fake
        .pinned_since(chan.id)
        .into_iter()
        .filter(|(at, _)| *at < before)
        .filter_map(|(at, id)| Some((at, find(&fake, chan, id)?)))
        .map(|(at, message)| json!({ "pinned_at": iso(at), "message": message }))
        .collect();
    let slots = if fake.is_blind(chan) { 0 } else { chan.size };
    for n in (0..slots).rev() {
        let at = ms_of(world.id_at(chan, n)) + 3_600_000;
        let gone = world.is_deleted(chan, n) || fake.is_deleted(world.id_at(chan, n));
        if at >= before || gone || !is_pinned(world, chan, n) {
            continue;
        }
        items.push(json!({ "pinned_at": iso(at), "message": build(world, fake.base(), chan, n) }));
        if items.len() > limit {
            break;
        }
    }
    let more = items.len() > limit;
    items.truncate(limit);
    Json(json!({ "items": items, "has_more": more })).into_response()
}

#[derive(Deserialize)]
pub struct After {
    after: Option<u64>,
    limit: Option<usize>,
}

pub async fn reactors(
    State(fake): State<Fake>,
    Path((channel, id, emoji)): Path<(u64, u64, String)>,
    Query(page): Query<After>,
) -> Response {
    let chan = match readable(&fake, channel) {
        Ok(chan) => chan,
        Err(refusal) => return *refusal,
    };
    let Some(message) = find(&fake, &chan, id) else {
        return error(StatusCode::NOT_FOUND, 10008, "Unknown Message");
    };
    let wanted = emoji.split(':').next().unwrap_or(&emoji);
    let count = message["reactions"]
        .as_array()
        .into_iter()
        .flatten()
        .find(|r| r["emoji"]["name"] == wanted)
        .and_then(|r| r["count"].as_u64())
        .unwrap_or(0);
    let people = &fake.world().people;
    let users: Vec<Value> = (0..count.min(people.count))
        .filter(|n| page.after.is_none_or(|after| people.id(*n) > after))
        .take(page.limit.unwrap_or(25).min(100))
        .map(|n| people.user(n))
        .collect();
    Json(users).into_response()
}

/// Only what the importer asks of it: how many messages some channels hold.
pub async fn search(State(fake): State<Fake>, RawQuery(query): RawQuery) -> Response {
    if fake.faults().read(|plan| plan.no_search) {
        let body = json!({ "message": "Index not yet available. Try again later", "code": 110_000,
            "documents_indexed": 0, "retry_after": 0 });
        return (StatusCode::ACCEPTED, Json(body)).into_response();
    }
    let query = query.unwrap_or_default();
    let asked: Vec<(&str, u64)> = query
        .split('&')
        .filter_map(|part| part.split_once('='))
        .filter_map(|(key, value)| Some((key, value.parse().ok()?)))
        .collect();
    let bound = |name| {
        asked
            .iter()
            .find(|(key, _)| *key == name)
            .map(|(_, id)| *id)
    };
    let (above, below) = (
        bound("min_id").unwrap_or(0),
        bound("max_id").unwrap_or(u64::MAX),
    );
    let is_asked = |id: u64| asked.contains(&("channel_id", id));
    let is_held = |plan: &Plan| plan.held_counts.iter().any(|id| is_asked(*id));
    while fake.faults().read(is_held) {
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    let is_whole = !asked.iter().any(|(key, _)| *key == "channel_id");
    if is_whole {
        return search_all(&fake, query.contains("has=file"), (above, below));
    }
    // A channel's threads are counted with it, as on Discord.
    let opened: Vec<Chan> = fake.opened().into_iter().map(|(chan, ..)| chan).collect();
    let made = fake.made();
    let all = fake.world().channels.iter().chain(&opened).chain(&made);
    let family: Vec<&Chan> = all
        .filter(|c| is_asked(c.id) || (c.is_thread() && c.parent.is_some_and(is_asked)))
        .collect();
    let family: Vec<&Chan> = family
        .into_iter()
        .filter(|chan| !fake.is_removed_channel(chan))
        .collect();
    if family.iter().any(|chan| fake.is_blind(chan)) {
        return missing_access();
    }
    let total = family
        .into_iter()
        .map(|chan| {
            let ids = fake.visible(chan);
            ids.iter().filter(|id| **id > above && **id < below).count()
        })
        .sum::<usize>() as i64
        + fake.faults().read(|plan| plan.miscounts_by);
    Json(json!({ "total_results": total, "messages": [], "doing_deep_historical_index": false }))
        .into_response()
}

/// Over the whole server: how many messages there are, or the newest ones that carry a file.
fn search_all(fake: &Fake, with_files: bool, (above, below): (u64, u64)) -> Response {
    let world = fake.world();
    let all = world.channels.iter().flat_map(|chan| {
        let ids = fake.visible(chan).into_iter();
        ids.filter(|id| *id > above && *id < below)
            .map(move |id| (id, chan))
    });
    if !with_files {
        return Json(json!({ "total_results": all.count(), "messages": [] })).into_response();
    }
    let read = all.filter_map(|(id, chan)| Some((id, fake.message_now(chan.id, id)?)));
    let mut found: Vec<(u64, Value)> = read
        .filter(|(_, message)| {
            message["attachments"]
                .as_array()
                .is_some_and(|it| !it.is_empty())
        })
        .collect();
    found.sort_unstable_by_key(|(id, _)| std::cmp::Reverse(*id));
    let some: Vec<Value> = found.iter().take(25).map(|(_, it)| json!([it])).collect();
    Json(json!({ "total_results": found.len(), "messages": some })).into_response()
}

pub async fn say(
    State(fake): State<Fake>,
    Path(channel): Path<u64>,
    Json(body): Json<Value>,
) -> Response {
    if let Err(refusal) = readable(&fake, channel) {
        return *refusal;
    }
    let id = fake.say(channel, 1, body["content"].as_str().unwrap_or(""));
    let sent = fake.added(channel).into_iter().find(|a| a.id == id);
    Json(sent.map(|a| a.value)).into_response()
}

pub async fn delete(State(fake): State<Fake>, Path((channel, id)): Path<(u64, u64)>) -> StatusCode {
    fake.delete(channel, id);
    StatusCode::NO_CONTENT
}
