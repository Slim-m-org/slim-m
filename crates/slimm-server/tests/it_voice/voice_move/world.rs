// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A room service that only keeps who is in which room, a server on top of it with two voice
//! channels, and a socket that collects the move frames.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::extract::State;
use axum::http::StatusCode;
use axum::routing::post;
use axum::{Json, Router};
use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use slimm_server::http::{self, AppState};
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::voice::{VoiceService, room_for_channel};
use tokio::net::TcpListener;
use tokio_tungstenite::connect_async;
use tokio_tungstenite::tungstenite::Message as WsMessage;
use tower::ServiceExt;

use crate::support;
use support::app::request_json;

type Rooms = Arc<Mutex<HashMap<String, Vec<String>>>>;

type Fake = (Rooms, Arc<AtomicBool>);

/// A room service whose rooms are whatever `rooms` holds, and which removes who it is told to
/// unless `failing` is set.
async fn fake_livekit(rooms: Rooms, failing: Arc<AtomicBool>) -> String {
    async fn list(State((rooms, _)): State<Fake>, Json(body): Json<Value>) -> Json<Value> {
        let room = body["room"].as_str().unwrap().to_owned();
        let ids = rooms
            .lock()
            .unwrap()
            .get(&room)
            .cloned()
            .unwrap_or_default();
        let participants: Vec<Value> = ids
            .into_iter()
            .map(|id| json!({ "identity": id, "name": id, "joined_at": 0, "tracks": [] }))
            .collect();
        Json(json!({ "participants": participants }))
    }
    async fn remove(
        State((rooms, failing)): State<Fake>,
        Json(body): Json<Value>,
    ) -> Result<Json<Value>, StatusCode> {
        if failing.load(Ordering::SeqCst) {
            return Err(StatusCode::INTERNAL_SERVER_ERROR);
        }
        let room = body["room"].as_str().unwrap().to_owned();
        let identity = body["identity"].as_str().unwrap();
        if let Some(list) = rooms.lock().unwrap().get_mut(&room) {
            list.retain(|id| id != identity);
        }
        Ok(Json(json!({})))
    }
    let router = Router::new()
        .route("/twirp/livekit.RoomService/ListParticipants", post(list))
        .route("/twirp/livekit.RoomService/RemoveParticipant", post(remove))
        .with_state((rooms, failing));
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        axum::serve(listener, router).await.unwrap();
    });
    format!("http://{addr}")
}

pub(super) struct World {
    pub(super) state: AppState,
    pub(super) rooms: Rooms,
    pub(super) sfu_failing: Arc<AtomicBool>,
    pub(super) admin: String,
    pub(super) mover: (UserId, String),
    pub(super) bob: (UserId, String),
    pub(super) carol: (UserId, String),
    pub(super) lobby: ChannelId,
    pub(super) games: ChannelId,
    pub(super) _guard: support::TestDbGuard,
}

pub(super) async fn world() -> World {
    let (store, guard) = support::new_store("slimm-voice-move").await;
    let admin = support::app::register_token(&store, "owner").await;
    let movers = store
        .create_role("movers", Permissions::MOVE_MEMBERS, false)
        .await
        .unwrap();
    let mover = support::app::register_id_token(&store, "mover").await;
    store.assign_role(mover.0, movers).await.unwrap();
    let bob = support::app::register_id_token(&store, "bob").await;
    let carol = support::app::register_id_token(&store, "carol").await;
    let lobby = store.create_channel("lobby", "voice").await.unwrap().id;
    let games = store.create_channel("games", "voice").await.unwrap().id;
    let rooms: Rooms = Arc::default();
    let sfu_failing = Arc::new(AtomicBool::new(false));
    let voice = VoiceService::for_test(
        &fake_livekit(rooms.clone(), sfu_failing.clone()).await,
        "APItestkey",
        "a-test-secret-of-at-least-32-characters",
    );
    let state = support::app::builder(store).voice(voice).build();
    let w = World {
        state,
        rooms,
        sfu_failing,
        admin,
        mover,
        bob,
        carol,
        lobby,
        games,
        _guard: guard,
    };
    w.put(w.lobby, &[w.bob.0, w.carol.0]);
    w
}

impl World {
    pub(super) fn put(&self, channel: ChannelId, who: &[UserId]) {
        self.rooms.lock().unwrap().insert(
            room_for_channel(channel),
            who.iter().map(ToString::to_string).collect(),
        );
    }

    pub(super) fn present(&self, channel: ChannelId) -> Vec<String> {
        let rooms = self.rooms.lock().unwrap();
        rooms
            .get(&room_for_channel(channel))
            .cloned()
            .unwrap_or_default()
    }

    pub(super) async fn move_to(
        &self,
        token: &str,
        from: ChannelId,
        who: UserId,
        to: ChannelId,
    ) -> StatusCode {
        self.move_raw(
            token,
            &from.to_string(),
            &who.to_string(),
            json!({ "to_channel_id": to.to_string() }),
        )
        .await
    }

    pub(super) async fn move_raw(
        &self,
        token: &str,
        from: &str,
        who: &str,
        body: Value,
    ) -> StatusCode {
        let uri = format!("/channels/{from}/voice/participants/{who}/move");
        http::router(self.state.clone())
            .oneshot(request_json("POST", &uri, token, body))
            .await
            .unwrap()
            .status()
    }
}

pub(super) type Client =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

pub(super) async fn connect(w: &World, addr: std::net::SocketAddr, token: &str) -> Client {
    let ctx = w.state.store.authenticate(token).await.unwrap().unwrap();
    let ticket = w.state.store.mint_ws_ticket(&ctx).await.unwrap().0;
    let (mut ws, _) = connect_async(format!("ws://{addr}/ws")).await.unwrap();
    ws.send(WsMessage::Text(
        json!({ "type": "hello", "ticket": ticket, "protocol": 1 }).to_string(),
    ))
    .await
    .unwrap();
    while let Some(Ok(WsMessage::Text(text))) = ws.next().await {
        let frame: Value = serde_json::from_str(text.as_str()).unwrap();
        if frame["type"] == "hello" {
            return ws;
        }
    }
    panic!("no hello ack");
}

/// Every `voice.moved` frame that arrives before the socket goes quiet.
pub(super) async fn frames(ws: &mut Client) -> Vec<Value> {
    let mut found = Vec::new();
    while let Ok(Some(Ok(WsMessage::Text(text)))) =
        tokio::time::timeout(Duration::from_millis(500), ws.next()).await
    {
        let frame: Value = serde_json::from_str(text.as_str()).unwrap();
        if frame["type"] == "voice.moved" {
            found.push(frame);
        }
    }
    found
}
