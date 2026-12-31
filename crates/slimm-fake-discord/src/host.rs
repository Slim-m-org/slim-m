// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! This made-up Discord as the gate of whoever hosts Spaces for others shows it to one of them:
//! another key, which goes with every request, another greeting, and a word on how the sync stands.

use std::sync::{Mutex, MutexGuard};

use axum::Json;
use axum::extract::State;
use axum::http::{Method, StatusCode};
use axum::response::{IntoResponse, Response};
use serde_json::{Value, json};

use crate::rest::{Fake, error};

#[derive(Default)]
pub struct Host(Mutex<Gate>);

#[derive(Default)]
struct Gate {
    /// The key this Space shows. None: this is Discord itself.
    key: Option<String>,
    /// How the sync stands. Null: the host has not spoken since the gate began.
    stands: Value,
    people: Option<Vec<String>>,
    beats: Vec<Option<u64>>,
    missed: Value,
    may_write: bool,
}

impl Host {
    fn gate(&self) -> MutexGuard<'_, Gate> {
        self.0.lock().expect("no panic holds this")
    }
}

/// Channels with their newest message, and whether the server itself changed.
type Missed<'a> = (&'a [(u64, Option<u64>)], bool);

impl Fake {
    /// From now on only `key` opens this, as at a gate.
    pub fn be_the_gate(&self, key: &str) {
        let mut gate = self.host().gate();
        gate.key = Some(key.to_owned());
        gate.may_write = true;
    }

    pub fn gate_key(&self) -> Option<String> {
        self.host().gate().key.clone()
    }

    /// What the gate answers when it is asked how the sync stands; null while it does not know.
    pub fn sync_stands(&self, stands: Value) {
        self.host().gate().stands = stands;
    }

    /// Says over the open line that it stands otherwise now.
    pub fn say_sync(&self, stands: Value) {
        self.sync_stands(stands.clone());
        self.log().send(("SYNC_UPDATE", stands));
    }

    /// Everybody whose pings are worth waking the Space for, as it said last.
    pub fn people_told(&self) -> Option<Vec<String>> {
        self.host().gate().people.clone()
    }

    /// The numbers that came with heartbeats.
    pub fn beats(&self) -> Vec<Option<u64>> {
        self.host().gate().beats.clone()
    }

    pub(crate) fn beat(&self, number: &Value) {
        self.host().gate().beats.push(number.as_u64());
    }

    /// What the next greeting says was missed: numbers of channels with the newest message in
    /// each. `None`: anything may have happened.
    pub fn say_missed(&self, missed: Option<Missed<'_>>) {
        let missed = missed.map(|(channels, is_server)| {
            let channels = channels.iter().map(|(channel, newest)| {
                let newest = newest.map(|id| id.to_string());
                (channel.to_string(), json!(newest))
            });
            json!({ "channels": channels.collect::<serde_json::Map<_, _>>(), "server": is_server })
        });
        self.host().gate().missed = json!(missed);
    }

    /// Whether the bot may use webhooks there, as the next greeting says.
    pub fn may_write(&self, may: bool) {
        self.host().gate().may_write = may;
    }

    /// What a gate puts into READY, once.
    pub(crate) fn greeted(&self, ready: &mut Value) {
        let mut gate = self.host().gate();
        ready["missed"] = gate.missed.take();
        ready["may_write"] = json!(gate.may_write);
    }

    /// What the gate never asks Discord for a Space.
    pub(crate) fn is_refused_here(&self, method: &Method, route: &str) -> bool {
        let is_read = *method == Method::GET;
        self.gate_key().is_some()
            && (is_read && route.ends_with("/bans")
                || is_read && route.starts_with("/guilds/") && route.ends_with("/webhooks")
                || route.ends_with("/threads/archived/private")
                || route.starts_with("/applications/") && !is_read)
    }
}

pub async fn stands(State(fake): State<Fake>) -> Response {
    let stands = fake.host().gate().stands.clone();
    match stands.is_null() {
        true => error(StatusCode::SERVICE_UNAVAILABLE, 0, "not yet"),
        false => Json(stands).into_response(),
    }
}

pub async fn people(State(fake): State<Fake>, Json(body): Json<Value>) -> StatusCode {
    let people = body["people"].as_array().into_iter().flatten();
    let people = people.map(|id| id.as_str().unwrap_or("not a text").to_owned());
    fake.host().gate().people = Some(people.collect());
    StatusCode::NO_CONTENT
}
