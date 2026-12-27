// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A stand-in for the push relay that gives out keys and accepts only those, and a server on it.

use std::collections::VecDeque;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::post;
use axum::{Json, Router};
use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::push::PushSender;
use slimm_server::push::registration::spawn_relay_registration;
use slimm_server::state::AppState;
use slimm_server::store::Store;
use sqlx::SqlitePool;
use tokio::net::TcpListener;

use crate::support::{TestDbGuard, app, new_store_with_pool};

#[derive(Default)]
struct Seen {
    /// What the next requests for a key get instead of one.
    refusals: VecDeque<(u16, Option<&'static str>)>,
    /// What each request for a key said.
    asked: Vec<Value>,
    issued: Vec<String>,
    accepted: Vec<String>,
    /// The key and the message count of each send.
    sends: Vec<(String, usize)>,
}

#[derive(Clone, Default)]
pub(super) struct StandIn {
    seen: Arc<Mutex<Seen>>,
}

impl StandIn {
    /// The relay on a port of its own, and its address.
    pub(super) async fn start() -> (Self, String) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let relay = Self::default();
        relay.clone().serve(listener);
        (relay, url)
    }

    pub(super) fn serve(self, listener: TcpListener) {
        let router = Router::new()
            .route("/v1/register", post(register))
            .route("/v1/send", post(send))
            .with_state(self);
        tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
    }

    fn seen(&self) -> MutexGuard<'_, Seen> {
        self.seen.lock().unwrap()
    }

    pub(super) fn refuse_next(&self, status: u16, retry_after: Option<&'static str>) {
        self.seen().refusals.push_back((status, retry_after));
    }

    /// As an administrator's purge does it.
    pub(super) fn forget_all_keys(&self) {
        self.seen().accepted.clear();
    }

    pub(super) fn asked(&self) -> Vec<Value> {
        self.seen().asked.clone()
    }

    pub(super) fn issued(&self) -> Vec<String> {
        self.seen().issued.clone()
    }

    /// The keys of the sends that were taken.
    pub(super) fn sent_with(&self) -> Vec<String> {
        let seen = self.seen();
        seen.sends.iter().map(|(key, _)| key.clone()).collect()
    }
}

async fn register(State(relay): State<StandIn>, body: Json<Value>) -> Response {
    let mut seen = relay.seen();
    seen.asked.push(body.0);
    if let Some((status, retry_after)) = seen.refusals.pop_front() {
        let status = StatusCode::from_u16(status).unwrap();
        let headers = retry_after.map(|seconds| [("retry-after", seconds)]);
        return (status, headers, Json(json!({"error": "no"}))).into_response();
    }
    let key = format!("smr_{}", uuid::Uuid::now_v7().simple());
    seen.issued.push(key.clone());
    seen.accepted.push(key.clone());
    Json(json!({ "key": key })).into_response()
}

async fn send(State(relay): State<StandIn>, headers: HeaderMap, body: Json<Value>) -> Response {
    let auth = headers["authorization"].to_str().unwrap();
    let key = auth.strip_prefix("Bearer ").unwrap().to_owned();
    let mut seen = relay.seen();
    if !seen.accepted.contains(&key) {
        return StatusCode::UNAUTHORIZED.into_response();
    }
    let messages = body["messages"].as_array().unwrap();
    let delivered = |message: &Value| json!({"token": message["token"], "status": "delivered"});
    let results: Vec<_> = messages.iter().map(delivered).collect();
    seen.sends.push((key, messages.len()));
    Json(json!({ "results": results })).into_response()
}

/// Far shorter than the real first pause, and long enough to look in between.
pub(super) const PAUSE: Duration = Duration::from_millis(40);

/// One database, on which servers start one after the other.
pub(super) struct World {
    pub(super) store: Store,
    pub(super) pool: SqlitePool,
    _guard: TestDbGuard,
}

impl World {
    pub(super) async fn new() -> Self {
        let (store, pool, guard) = new_store_with_pool("slimm-push-register").await;
        Self {
            store,
            pool,
            _guard: guard,
        }
    }

    /// Starts a server the way `run` does, with these two settings as a compose file hands them on.
    pub(super) async fn start(&self, relay_url: &str, key: &str) -> AppState {
        let settings = [("PUSH_RELAY_URL", relay_url), ("PUSH_RELAY_KEY", key)];
        let settings = settings.map(|(name, value)| (name.to_owned(), value.to_owned()));
        let config: Config = envy::from_iter(settings).unwrap();
        let push = PushSender::with_debounce_window_ms(&config, 1).unwrap();
        let push = push.with_registration_pause(PAUSE);
        push.recall_relay_key(&self.store).await;
        spawn_relay_registration(&push, self.store.clone());
        app::builder(self.store.clone()).push(push).build()
    }

    /// The stored keys as they lie in the database, by relay.
    pub(super) async fn rows(&self) -> Vec<(String, Option<String>)> {
        sqlx::query_as("SELECT relay_url, sealed_key FROM push_relay_keys ORDER BY relay_url")
            .fetch_all(&self.pool)
            .await
            .unwrap()
    }

    /// As if the last request for a key was more than a day ago.
    pub(super) async fn a_day_passes(&self) {
        sqlx::query("UPDATE push_relay_keys SET next_try_at = 0")
            .execute(&self.pool)
            .await
            .unwrap();
    }
}
