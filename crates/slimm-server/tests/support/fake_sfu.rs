// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A LiveKit room service that records the calls it receives, so a test proves a request reached the SFU,
//! and lists whoever a test seated in the room.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use axum::routing::post;
use axum::{Json, Router};
use serde_json::{Value, json};
use slimm_server::ids::UserId;
use tokio::net::TcpListener;

/// The bodies of each call kind, the bearer token that came with each `DeleteRoom`, and the
/// participants `ListParticipants` answers with.
#[derive(Clone, Default)]
pub struct RecordingRoomService {
    pub removed: Arc<Mutex<Vec<Value>>>,
    pub updates: Arc<Mutex<Vec<Value>>>,
    pub deleted: Arc<Mutex<Vec<Value>>>,
    pub bearers: Arc<Mutex<Vec<String>>>,
    /// The room each `ListParticipants` asked about.
    pub listed: Arc<Mutex<Vec<String>>>,
    roster: Arc<Mutex<Vec<Value>>>,
    rooms: Arc<Mutex<HashMap<String, Vec<Value>>>>,
    listing_delay: Arc<Mutex<Duration>>,
    update_delay: Arc<Mutex<Duration>>,
    removal_delay: Arc<Mutex<Option<Duration>>>,
    failing_listings: Arc<AtomicBool>,
    failing_removals: Arc<AtomicBool>,
    failing_updates: Arc<AtomicBool>,
    /// How many more updates of each identity are refused.
    refused_updates: Arc<Mutex<HashMap<String, usize>>>,
}

impl RecordingRoomService {
    /// Makes every `ListParticipants` answer a server error until turned off.
    pub fn fail_listings(&self, failing: bool) {
        self.failing_listings.store(failing, Ordering::SeqCst);
    }

    /// Makes every `RemoveParticipant` answer a server error until turned off.
    pub fn fail_removals(&self, failing: bool) {
        self.failing_removals.store(failing, Ordering::SeqCst);
    }

    /// Makes every `UpdateParticipant` answer a server error until turned off.
    pub fn fail_updates(&self, failing: bool) {
        self.failing_updates.store(failing, Ordering::SeqCst);
    }

    /// Refuses the next `times` updates of `user` alone, which then change nothing in the room.
    pub fn refuse_updates_of(&self, user: UserId, times: usize) {
        let mut refused = self.refused_updates.lock().unwrap();
        refused.insert(user.to_string(), times);
    }

    fn refuses_update(&self, body: &Value) -> bool {
        let mut refused = self.refused_updates.lock().unwrap();
        match refused.get_mut(body["identity"].as_str().unwrap_or_default()) {
            Some(left) if *left > 0 => {
                *left -= 1;
                true
            }
            _ => false,
        }
    }

    /// Makes these users the room's participants, each with a session id derived from its user id.
    pub fn seat(&self, users: &[UserId]) {
        *self.roster.lock().unwrap() = participants(users);
    }

    /// Seats these users in `room` alone; a room never seated this way answers with [`Self::seat`]'s list.
    pub fn seat_in(&self, room: &str, users: &[UserId]) {
        self.rooms
            .lock()
            .unwrap()
            .insert(room.to_owned(), participants(users));
    }

    /// Seats these users in `room` alone, each with the unix millisecond they joined at.
    pub fn seat_joined_in(&self, room: &str, users: &[(UserId, i64)]) {
        let seated = users
            .iter()
            .map(|(user, at)| {
                json!({ "identity": user.to_string(), "sid": format!("PA_{user}"), "joined_at_ms": at })
            })
            .collect();
        self.rooms.lock().unwrap().insert(room.to_owned(), seated);
    }

    /// Like [`Self::seat`], with each connection `ACTIVE`: signalling and media both up.
    pub fn seat_active(&self, users: &[UserId]) {
        *self.roster.lock().unwrap() = users
            .iter()
            .map(|user| {
                json!({ "identity": user.to_string(), "sid": format!("PA_{user}"), "state": "ACTIVE" })
            })
            .collect();
    }

    /// Answers `ListParticipants` with exactly these participant entries, tracks and attributes included.
    pub fn seat_listing(&self, participants: Vec<Value>) {
        *self.roster.lock().unwrap() = participants;
    }

    /// [`Self::seat_listing`] for `room` alone.
    pub fn seat_in_listing(&self, room: &str, participants: Vec<Value>) {
        self.rooms
            .lock()
            .unwrap()
            .insert(room.to_owned(), participants);
    }

    /// Later listings carry the attributes set here, and an empty value takes one away.
    fn apply_attributes(&self, update: &Value) {
        let Some(set) = update["attributes"].as_object() else {
            return;
        };
        let mut rooms = self.rooms.lock().unwrap();
        let mut everywhere = self.roster.lock().unwrap();
        let present = match rooms.get_mut(update["room"].as_str().unwrap_or_default()) {
            Some(seated) => seated,
            None => &mut *everywhere,
        };
        for person in present
            .iter_mut()
            .filter(|p| p["identity"] == update["identity"])
        {
            for (name, value) in set {
                match value.as_str() {
                    Some("") | None => {
                        if let Some(held) =
                            person.get_mut("attributes").and_then(Value::as_object_mut)
                        {
                            held.remove(name);
                        }
                    }
                    Some(_) => person["attributes"][name] = value.clone(),
                }
            }
        }
    }

    /// Makes every later `ListParticipants` answer only after `delay`, as a slow SFU would.
    pub fn delay_listing(&self, delay: Duration) {
        *self.listing_delay.lock().unwrap() = delay;
    }

    /// Makes every later `UpdateParticipant` answer only `delay` after it was recorded.
    pub fn delay_updates(&self, delay: Duration) {
        *self.update_delay.lock().unwrap() = delay;
    }

    /// Makes every later `RemoveParticipant` answer only after `delay`, the person listed until then
    /// and gone from the listing afterwards.
    pub fn delay_removals(&self, delay: Duration) {
        *self.removal_delay.lock().unwrap() = Some(delay);
    }

    fn unseat(&self, body: &Value) {
        let stays = |person: &Value| person["identity"] != body["identity"];
        let room = body["room"].as_str().unwrap_or_default();
        match self.rooms.lock().unwrap().get_mut(room) {
            Some(seated) => seated.retain(stays),
            None => self.roster.lock().unwrap().retain(stays),
        }
    }

    /// Like [`Self::seat`], with `sharers` publishing a screen share.
    pub fn seat_sharing(&self, users: &[UserId], sharers: &[UserId]) {
        *self.roster.lock().unwrap() = users
            .iter()
            .map(|user| {
                let tracks = if sharers.contains(user) {
                    json!([{ "source": "SCREEN_SHARE", "type": "VIDEO" }])
                } else {
                    json!([])
                };
                json!({ "identity": user.to_string(), "sid": format!("PA_{user}"), "tracks": tracks })
            })
            .collect();
    }

    /// Like [`Self::seat`], with the unix millisecond each user joined at.
    pub fn seat_joined(&self, users: &[(UserId, i64)]) {
        *self.roster.lock().unwrap() = users
            .iter()
            .map(|(user, at)| {
                json!({ "identity": user.to_string(), "sid": format!("PA_{user}"), "joined_at_ms": at })
            })
            .collect();
    }
}

fn participants(users: &[UserId]) -> Vec<Value> {
    users
        .iter()
        .map(|user| json!({ "identity": user.to_string(), "sid": format!("PA_{user}") }))
        .collect()
}

async fn list_participants(
    State(recorder): State<RecordingRoomService>,
    Json(body): Json<Value>,
) -> Result<Json<Value>, StatusCode> {
    let room = body["room"].as_str().unwrap_or_default();
    recorder.listed.lock().unwrap().push(room.to_owned());
    let delay = *recorder.listing_delay.lock().unwrap();
    tokio::time::sleep(delay).await;
    if recorder.failing_listings.load(Ordering::SeqCst) {
        return Err(StatusCode::INTERNAL_SERVER_ERROR);
    }
    let seated = recorder.rooms.lock().unwrap().get(room).cloned();
    let present = seated.unwrap_or_else(|| recorder.roster.lock().unwrap().clone());
    Ok(Json(json!({ "participants": present })))
}

async fn remove_participant(
    State(recorder): State<RecordingRoomService>,
    Json(body): Json<Value>,
) -> StatusCode {
    if recorder.failing_removals.load(Ordering::SeqCst) {
        return StatusCode::INTERNAL_SERVER_ERROR;
    }
    let delay = *recorder.removal_delay.lock().unwrap();
    if let Some(delay) = delay {
        tokio::time::sleep(delay).await;
        recorder.unseat(&body);
    }
    recorder.removed.lock().unwrap().push(body);
    StatusCode::OK
}

async fn update_participant(
    State(recorder): State<RecordingRoomService>,
    Json(body): Json<Value>,
) -> StatusCode {
    if recorder.refuses_update(&body) {
        return StatusCode::INTERNAL_SERVER_ERROR;
    }
    recorder.apply_attributes(&body);
    recorder.updates.lock().unwrap().push(body);
    let delay = *recorder.update_delay.lock().unwrap();
    tokio::time::sleep(delay).await;
    if recorder.failing_updates.load(Ordering::SeqCst) {
        return StatusCode::INTERNAL_SERVER_ERROR;
    }
    StatusCode::OK
}

async fn delete_room(
    State(recorder): State<RecordingRoomService>,
    headers: HeaderMap,
    Json(body): Json<Value>,
) -> StatusCode {
    let bearer = headers["authorization"].to_str().unwrap().to_owned();
    recorder.bearers.lock().unwrap().push(bearer);
    recorder.deleted.lock().unwrap().push(body);
    StatusCode::OK
}

/// Serves `recorder` on a free local port and returns its base URL.
pub async fn spawn_sfu(recorder: RecordingRoomService) -> String {
    let router = Router::new()
        .route(
            "/twirp/livekit.RoomService/ListParticipants",
            post(list_participants),
        )
        .route(
            "/twirp/livekit.RoomService/RemoveParticipant",
            post(remove_participant),
        )
        .route(
            "/twirp/livekit.RoomService/UpdateParticipant",
            post(update_participant),
        )
        .route("/twirp/livekit.RoomService/DeleteRoom", post(delete_room))
        .with_state(recorder);
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        axum::serve(listener, router).await.unwrap();
    });
    format!("http://{addr}")
}
