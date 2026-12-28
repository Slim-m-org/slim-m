// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A deployment with encrypted calls switched on, and apps old and new that join them.

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::config::EncryptedCalls;
use slimm_server::http::{self, AppState};
use slimm_server::store::Store;
use slimm_server::voice::VoiceService;

use super::app::{Account, call_as, register_account};
use super::fake_sfu::{RecordingRoomService, spawn_sfu};
use super::ws::{Client, connect, serve};

pub const NEW_APP: &str = "?encryption=1";
pub const OLD_APP: &str = "";

pub struct EncryptedWorld {
    pub router: Router,
    pub state: AppState,
    pub admin: Account,
    pub ann: Account,
    pub ben: Account,
    /// The conversation of ann and ben.
    pub dm: String,
    _db: super::TestDbGuard,
}

pub async fn voice(level: EncryptedCalls) -> VoiceService {
    let url = spawn_sfu(RecordingRoomService::default()).await;
    VoiceService::for_test(&url, "key", "a-secret-at-least-32-chars-long!")
        .with_encrypted_calls(level)
}

impl EncryptedWorld {
    pub async fn start(level: EncryptedCalls) -> Self {
        let (store, db) = super::new_store("slimm-encrypted-calls").await;
        let admin = register_account(&store, "admin").await;
        let ann = register_account(&store, "ann").await;
        let ben = register_account(&store, "ben").await;
        let state = Self::state(store, level).await;
        let mut world = Self {
            router: http::router(state.clone()),
            state,
            admin,
            ann,
            ben,
            dm: String::new(),
            _db: db,
        };
        let to_ben = format!("/dms/{}", world.ben.id);
        let (status, body) = world.asks(&world.ann, "POST", &to_ben, None).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        world.dm = body["channel_id"].as_str().unwrap().to_owned();
        world
    }

    pub async fn state(store: Store, level: EncryptedCalls) -> AppState {
        super::app::builder(store).voice(voice(level).await).build()
    }

    /// The server starts anew: it knows the running calls and nobody in them.
    pub async fn restarts(&mut self) {
        let level = self.state.voice.encrypted_calls().level();
        let store = self.state.store.clone();
        let calls = store.running_calls().await.unwrap();
        self.state = Self::state(store, level).await;
        let registry = self.state.voice.encrypted_calls();
        registry.resume(calls, std::time::Instant::now());
        self.router = http::router(self.state.clone());
    }

    pub async fn asks(
        &self,
        who: &Account,
        method: &str,
        uri: &str,
        body: Option<Value>,
    ) -> (StatusCode, Value) {
        call_as(&self.router, method, uri, &who.token, body).await
    }

    /// Asks to join; `app` is what the app says about itself in the query.
    pub async fn token(&self, who: &Account, channel: &str, app: &str) -> (StatusCode, Value) {
        let uri = format!("/channels/{channel}/voice/token{app}");
        self.asks(who, "POST", &uri, None).await
    }

    /// Joins and shows a sign of life; hands back what the call is.
    pub async fn joins(&self, who: &Account, channel: &str, app: &str) -> Value {
        let (status, body) = self.token(who, channel, app).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        let uri = format!("/channels/{channel}/voice/heartbeat");
        let (status, _) = self.asks(who, "POST", &uri, None).await;
        assert_eq!(status, StatusCode::NO_CONTENT);
        body["call"].clone()
    }

    pub async fn leaves(&self, who: &Account, channel: &str) {
        let uri = format!("/channels/{channel}/voice/heartbeat");
        let (status, _) = self.asks(who, "DELETE", &uri, None).await;
        assert_eq!(status, StatusCode::NO_CONTENT);
    }

    /// Joins with a new app and brings its card; hands back the call's id, the card's and the answer.
    pub async fn joins_with_card(
        &self,
        who: &Account,
        channel: &str,
        mark: u8,
    ) -> (String, String, Value) {
        let call = self.joins(who, channel, NEW_APP).await;
        assert_eq!(call["encrypted"], true, "{call}");
        let call_id = call["call_id"].as_str().unwrap().to_owned();
        let (card, id) = super::call_cards::card(&call_id, channel, &who.id.to_string(), mark);
        let (status, body) = self.brings(who, channel, &card).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        (call_id, id, body)
    }

    pub async fn brings(&self, who: &Account, channel: &str, card: &str) -> (StatusCode, Value) {
        let uri = format!("/channels/{channel}/voice/card");
        self.asks(who, "PUT", &uri, Some(json!({ "card": card })))
            .await
    }

    pub async fn forbids(&self, allowed: bool) {
        let body = json!({ "allowed": allowed });
        let (status, body) = self
            .asks(&self.admin, "PATCH", "/space/encrypted-calls", Some(body))
            .await;
        assert_eq!(status, StatusCode::OK, "{body}");
    }

    pub async fn creates(&self, body: Value) -> (StatusCode, Value) {
        self.asks(&self.admin, "POST", "/channels", Some(body))
            .await
    }

    pub async fn voice_channel(&self, name: &str) -> Value {
        let (status, body) = self.creates(json!({ "name": name, "kind": "voice" })).await;
        assert!(status.is_success(), "{body}");
        body
    }

    pub async fn bot(&self) -> Account {
        let body = json!({ "username": "jukebox" });
        let (status, body) = self.asks(&self.admin, "POST", "/bots", Some(body)).await;
        assert_eq!(status, StatusCode::CREATED, "{body}");
        let id = body["bot"]["user_id"].as_str().unwrap().parse().unwrap();
        Account {
            id: slimm_server::ids::UserId(id),
            token: body["token"].as_str().unwrap().to_owned(),
        }
    }

    pub async fn socket(&self, who: &Account) -> Client {
        let ctx = self.state.store.authenticate(&who.token).await;
        let ticket = self
            .state
            .store
            .mint_ws_ticket(&ctx.unwrap().unwrap())
            .await;
        connect(serve(self.state.clone()).await, &ticket.unwrap().0).await
    }
}
