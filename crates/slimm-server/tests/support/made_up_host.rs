// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A made-up host on the other end of the line, which answers from the examples both sides share
//! (tests/fixtures/host_line.json) and keeps what it was asked.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::body::Bytes;
use axum::extract::{Path, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::post;
use axum::{Extension, Router};
use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::data_key::DataKey;
use slimm_server::discord::import::Imports;
use slimm_server::host_line::HostLine;
use slimm_server::http::linked_accounts::DiscordLinks;
use slimm_server::store::Store;
use sqlx::SqlitePool;

use super::app::call;

pub const RESET_PAGE: &str = "https://host.example/way-back";

pub fn examples() -> Value {
    serde_json::from_str(include_str!("../fixtures/host_line.json")).unwrap()
}

/// How the host says things stand in `example`.
pub fn state(example: &str) -> Value {
    let state = examples()["states"][example].clone();
    assert!(state.is_object(), "no example {example}");
    state
}

fn word(name: &str) -> String {
    examples()["key"][name].as_str().unwrap().to_owned()
}

/// What the host shows this server.
pub fn hosts_word() -> String {
    word("from_host")
}

#[derive(Default)]
struct Told {
    asked: Vec<(String, Value)>,
    answers: HashMap<String, (StatusCode, Vec<u8>)>,
    delay: Duration,
}

#[derive(Clone, Default)]
pub struct MadeUpHost(Arc<Mutex<Told>>);

impl MadeUpHost {
    async fn serve(&self) -> String {
        let app = Router::new()
            .route("/line/{what}", post(answer))
            .with_state(self.clone());
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let at = format!("http://{}/line/", listener.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(listener, app).await });
        at
    }

    pub fn says(&self, what: &str, status: StatusCode, body: impl Into<Vec<u8>>) {
        let mut told = self.0.lock().unwrap();
        told.answers.insert(what.to_owned(), (status, body.into()));
    }

    pub fn is(&self, example: &str) {
        self.says("state", StatusCode::OK, state(example).to_string());
    }

    pub fn takes(&self, delay: Duration) {
        self.0.lock().unwrap().delay = delay;
    }

    /// Everything asked since the last time, without the name of the owner.
    pub fn asked(&self) -> Vec<(String, Value)> {
        std::mem::take(&mut self.0.lock().unwrap().asked)
    }
}

async fn answer(
    State(host): State<MadeUpHost>,
    Path(what): Path<String>,
    headers: HeaderMap,
    body: Bytes,
) -> (StatusCode, Vec<u8>) {
    let shown = headers["authorization"].to_str().unwrap();
    if shown != format!("Bearer {}", word("from_space")) {
        return (StatusCode::UNAUTHORIZED, Vec::new());
    }
    let (delay, answer) = {
        let mut told = host.0.lock().unwrap();
        told.asked
            .push((what.clone(), serde_json::from_slice(&body).unwrap()));
        (told.delay, told.answers.get(&what).cloned())
    };
    tokio::time::sleep(delay).await;
    let page = json!({ "url": format!("https://host.example/{what}"), "seconds": 60 });
    answer.unwrap_or_else(|| match what.as_str() {
        "page" | "trip" => (StatusCode::OK, page.to_string().into()),
        _ => (StatusCode::OK, state("nothing").to_string().into()),
    })
}

/// A Space of somebody the host looks after.
pub struct Hosted {
    pub app: Router,
    pub host: MadeUpHost,
    pub store: Store,
    pub pool: SqlitePool,
    pub hub: slimm_server::hub::Hub,
    pub owner: super::app::Account,
    _guard: super::TestDbGuard,
}

pub const PASSWORD: &str = "correct-horse-battery";
/// The key of a server that is not on the line, which counts for nothing here.
pub const GATE_KEY: &str = "gate.key";

pub async fn hosted(prefix: &str) -> Hosted {
    let (store, pool, guard) = super::new_store_with_pool(prefix).await;
    let host = MadeUpHost::default();
    let config = Config {
        host_line_url: Some(host.serve().await),
        host_reset_url: Some(RESET_PAGE.into()),
        move_gate_url: Some("http://127.0.0.1:9".into()),
        move_gate_key: Some(GATE_KEY.into()),
        discord_link_url: Some("https://host.example/who?space=chess".into()),
        ..Config::default()
    };
    let key = DataKey::from_bytes(std::array::from_fn(|at| at as u8));
    let line = HostLine::new(&config, &key).unwrap().unwrap();
    let links = DiscordLinks::new(&config, Some(&line)).unwrap().unwrap();
    let hub = slimm_server::hub::Hub::new();
    let auth = slimm_server::auth::Auth::new(2).unwrap();
    let hash = auth.hash_password(PASSWORD.to_owned()).await.unwrap();
    let account = store.create_account("maya", "Maya", &hash).await.unwrap();
    store.bootstrap_deployment(account.id).await.unwrap();
    let token = store.open_session(account.id, "laptop").await.unwrap();
    let mut state = super::app::builder(store.clone())
        .auth(auth)
        .hub(hub.clone())
        .build();
    // With the older key as well, so that a test can show that it opens nothing.
    state.discord_imports = Imports::new(&config);
    let app = slimm_server::http::router(state)
        .layer(Extension(links))
        .layer(Extension(line));
    Hosted {
        app,
        host,
        store,
        pool,
        hub,
        owner: super::app::Account {
            id: account.id,
            token: token.access_token,
        },
        _guard: guard,
    }
}

impl Hosted {
    /// The owner asks for something.
    pub async fn ask(&self, (method, path): (&str, &str), body: Value) -> (StatusCode, Value) {
        let body = (!body.is_null()).then_some(body);
        call(&self.app, method, path, Some(&self.owner.token), body).await
    }

    /// Whoever hosts this Space asks for something, showing `word`.
    pub async fn host_asks(
        &self,
        word: Option<&str>,
        (method, path): (&str, &str),
        body: Value,
    ) -> (StatusCode, Value) {
        let body = (!body.is_null()).then_some(body);
        let mut request = super::app::request(method, path, Some(GATE_KEY), body);
        if let Some(word) = word {
            let headers = request.headers_mut();
            headers.insert("slimm-host", word.parse().unwrap());
        }
        let app = self.app.clone();
        let answer = tower::ServiceExt::oneshot(app, request).await.unwrap();
        (answer.status(), super::app::json_body_or_null(answer).await)
    }
}
