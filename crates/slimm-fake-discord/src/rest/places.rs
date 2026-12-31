// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Channels that are made, changed and deleted while somebody listens.

use std::collections::{HashMap, HashSet};

use axum::Json;
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use serde_json::{Map, Value, json};

use super::changes::Overwrite;
use super::guild::channel_now;
use super::{Fake, error};
use crate::seed::ms_of;
use crate::world::{Chan, Form};

#[derive(Default)]
pub struct Places {
    made: Vec<Chan>,
    changed: HashMap<u64, Map<String, Value>>,
    removed: HashSet<u64>,
}

impl Places {
    pub fn is_removed(&self, chan: &Chan) -> bool {
        let of_parent = chan.is_thread() && chan.parent.is_some_and(|p| self.removed.contains(&p));
        self.removed.contains(&chan.id) || of_parent
    }

    pub fn made(&self, id: u64) -> Option<&Chan> {
        self.made.iter().find(|chan| chan.id == id)
    }

    pub fn change(&self, value: &mut Value, id: u64) {
        for (name, part) in self.changed.get(&id).into_iter().flatten() {
            value[name] = part.clone();
        }
    }
}

/// Discord writes the names of text channels small and without spaces.
fn name_of(kind: u8, name: &str) -> String {
    match kind {
        0 | 5 => name.trim().to_lowercase().replace(' ', "-"),
        _ => name.trim().to_owned(),
    }
}

impl Fake {
    pub(super) fn made_channels(&self) -> Vec<Chan> {
        let changes = self.changes();
        let made = changes.places.made.iter();
        made.filter(|chan| !changes.places.is_removed(chan))
            .cloned()
            .collect()
    }

    /// Channels made since the beginning, as they are now.
    pub fn made(&self) -> Vec<Value> {
        let made = self.made_channels().into_iter();
        made.filter_map(|chan| channel_now(self, chan.id)).collect()
    }

    /// Somebody makes a channel; 4 is a category, 0 one for text, 2 one for voice.
    pub fn make_channel(&self, kind: u8, name: &str, parent: Option<u64>) -> u64 {
        let id = self.make_quietly(kind, name, parent);
        self.tell("CHANNEL_CREATE", channel_now(self, id).unwrap_or_default());
        id
    }

    /// Like `make_channel`, but nobody hears of it yet.
    pub fn make_quietly(&self, kind: u8, name: &str, parent: Option<u64>) -> u64 {
        let id = self.new_id();
        let chan = Chan {
            id,
            kind,
            name: name_of(kind, name),
            parent,
            position: 90,
            size: 0,
            start_ms: ms_of(id),
            step_ms: 2,
            form: Form::Channel,
            archived: false,
        };
        let mut changes = self.changes();
        changes.places.made.push(chan);
        let topic = Map::from_iter([("topic".to_owned(), Value::Null)]);
        changes.places.changed.insert(id, topic);
        id
    }

    /// Makes an empty text channel, or with `None` a category.
    pub fn add_channel(&self, category: Option<u64>, name: &str, rules: &[Overwrite]) -> u64 {
        let id = self.make_quietly(if category.is_some() { 0 } else { 4 }, name, category);
        self.set_rules(id, rules);
        id
    }

    /// `parts` are the fields that are different now: name, topic or `parent_id`.
    pub fn change_place(&self, id: u64, parts: &Value) {
        let kind = self.chan(id).map_or(0, |chan| chan.kind);
        let mut changes = self.changes();
        let changed = changes.places.changed.entry(id).or_default();
        for (name, part) in parts.as_object().into_iter().flatten() {
            let part = match (name.as_str(), part.as_str()) {
                ("name", Some(text)) => json!(name_of(kind, text)),
                ("topic", Some("")) => Value::Null,
                _ => part.clone(),
            };
            changed.insert(name.clone(), part);
        }
        drop(changes);
        self.announce_channel(id);
    }

    /// It never was gone; Discord only answered so.
    pub fn bring_channel_back(&self, id: u64) {
        self.changes().places.removed.remove(&id);
    }

    pub fn remove_channel(&self, id: u64) {
        let was = channel_now(self, id).unwrap_or_default();
        self.changes().places.removed.insert(id);
        self.tell("CHANNEL_DELETE", was);
    }
}

pub async fn create(
    State(fake): State<Fake>,
    Path(guild): Path<u64>,
    Json(body): Json<Value>,
) -> Response {
    let name = body["name"].as_str().unwrap_or("");
    if guild != fake.world().guild || !(1..=100).contains(&name.chars().count()) {
        return error(StatusCode::BAD_REQUEST, 50035, "Invalid Form Body");
    }
    let parent = body["parent_id"].as_str().and_then(|id| id.parse().ok());
    let kind = body["type"]
        .as_u64()
        .and_then(|kind| u8::try_from(kind).ok());
    let id = fake.make_channel(kind.unwrap_or(0), name, parent);
    if body["topic"].is_string() {
        fake.change_place(id, &json!({ "topic": body["topic"] }));
    }
    let made = channel_now(&fake, id).unwrap_or_default();
    (StatusCode::CREATED, Json(made)).into_response()
}

pub async fn change(
    State(fake): State<Fake>,
    Path(channel): Path<u64>,
    Json(body): Json<Value>,
) -> Response {
    if fake.chan(channel).is_none() {
        return error(StatusCode::NOT_FOUND, 10003, "Unknown Channel");
    }
    fake.change_place(channel, &body);
    Json(channel_now(&fake, channel).unwrap_or_default()).into_response()
}

pub async fn remove(State(fake): State<Fake>, Path(channel): Path<u64>) -> Response {
    let Some(was) = channel_now(&fake, channel) else {
        return error(StatusCode::NOT_FOUND, 10003, "Unknown Channel");
    };
    fake.remove_channel(channel);
    Json(was).into_response()
}
