// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A Space, a workspace's export and the way from one to the other.

use std::time::Duration;

use axum::body::Body;
use axum::http::{Method, Request, StatusCode, header};
use serde_json::{Value, json};
use slimm_fake_slack::{files, small};
use slimm_server::config::Config;
use slimm_server::discord::import::{Imports, SlackOrigins, SlackSettings};
use slimm_server::http::AppState;
use slimm_server::ids::UserId;
use slimm_server::media::Media;
use slimm_server::permissions::Permissions;
use slimm_server::store::Store;
use sqlx::SqlitePool;
use tower::ServiceExt as _;

use crate::support::app::{call_as, json_body_or_null};
use crate::support::{self, TestDbGuard, TestDirGuard};

pub const NAME: &str = "Harbour Slack export Aug 14 2014 - Nov 14 2023.zip";

pub struct Desk {
    pub state: AppState,
    pub pool: SqlitePool,
    pub owner: UserId,
    pub token: String,
    /// Where the workspace's files lie.
    pub at: String,
    pub media: std::path::PathBuf,
    pub settings: SlackSettings,
    _db: TestDbGuard,
    _dir: TestDirGuard,
}

fn state_of(store: Store, settings: &SlackSettings, media: &std::path::Path) -> AppState {
    let mut state = support::app::state(store);
    state.discord_imports = Imports::new(&Config::default()).with_slack(settings.clone());
    state.media = Media::new(media, 50 * 1024 * 1024).unwrap();
    state
}

impl Desk {
    pub async fn new(prefix: &str) -> Self {
        Self::with_most(prefix, 1 << 30).await
    }

    pub async fn with_most(prefix: &str, most_bytes: u64) -> Self {
        let at = files::serve().await.unwrap();
        let settings = SlackSettings {
            is_on: true,
            most_bytes,
            origins: SlackOrigins(vec![at.clone()]),
        };
        let (store, pool, db) = support::new_store_with_pool(prefix).await;
        let (media, dir) = TestDirGuard::new(prefix);
        let owner = store.create_user("admin", "Admin").await.unwrap().id;
        let rights = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
        store.create_role("everyone", rights, true).await.unwrap();
        let all = Permissions::ADMINISTRATOR;
        let keeper = store.create_role("keeper", all, false).await.unwrap();
        store.assign_role(owner, keeper).await.unwrap();
        let token = store.open_session(owner, "cli").await.unwrap().access_token;
        Self {
            state: state_of(store, &settings, &media),
            pool,
            owner,
            token,
            at,
            media,
            settings,
            _db: db,
            _dir: dir,
        }
    }

    pub fn small(&self, is_full: bool) -> Vec<u8> {
        small::packed(&small::export(&self.at, is_full))
    }

    /// The same Space after its process died: nothing in memory is left.
    pub async fn restarted(&mut self) {
        self.state.discord_imports.halt().await;
        self.state = state_of(self.state.store.clone(), &self.settings, &self.media);
        slimm_server::discord::import::spawn_resume(self.state.clone());
    }

    pub async fn ask_as(
        &self,
        token: &str,
        route: (&str, &str),
        body: Value,
    ) -> (StatusCode, Value) {
        let app = slimm_server::http::router(self.state.clone());
        let body = (!body.is_null()).then_some(body);
        call_as(&app, route.0, route.1, token, body).await
    }

    pub async fn ask(&self, route: (&str, &str), body: Value) -> (StatusCode, Value) {
        self.ask_as(&self.token, route, body).await
    }

    pub async fn begin(&self, size: usize) -> (StatusCode, Value) {
        let body = json!({ "file_name": NAME, "size": size });
        self.ask(("POST", "/slack-import"), body).await
    }

    pub async fn part(&self, offset: usize, bytes: &[u8]) -> (StatusCode, Value) {
        let app = slimm_server::http::router(self.state.clone());
        let request = Request::builder()
            .method(Method::PUT)
            .uri(format!("/slack-import/file?offset={offset}"))
            .header(header::AUTHORIZATION, format!("Bearer {}", self.token))
            .body(Body::from(bytes.to_vec()))
            .unwrap();
        let answer = app.oneshot(request).await.unwrap();
        (answer.status(), json_body_or_null(answer).await)
    }

    pub async fn import(&self) -> Value {
        let (status, all) = self.ask(("GET", "/discord-import"), Value::Null).await;
        assert_eq!(status, StatusCode::OK, "{all}");
        all["import"].clone()
    }

    pub async fn until(&self, states: &[&str]) -> Value {
        let began = std::time::Instant::now();
        loop {
            let import = self.import().await;
            if states.contains(&import["state"].as_str().unwrap()) {
                return import;
            }
            let waited = began.elapsed();
            assert!(
                waited < Duration::from_secs(60),
                "still waiting: {import:#}"
            );
            // Asking more often runs into the limit for one person when the machine is busy.
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    }

    /// The whole file arrives and is read.
    pub async fn give(&self, zip: &[u8]) -> Value {
        let (status, answer) = self.begin(zip.len()).await;
        assert_eq!(status, StatusCode::CREATED, "{answer}");
        let (status, answer) = self.part(0, zip).await;
        assert_eq!(status, StatusCode::OK, "{answer}");
        self.until(&["ready", "failed"]).await
    }

    pub async fn start(&self) {
        let body = json!({ "options": {} });
        let (status, answer) = self.ask(("POST", "/discord-import/start"), body).await;
        assert_eq!(status, StatusCode::OK, "{answer}");
    }

    /// From the file to the end of the copy.
    pub async fn copy(&self, zip: &[u8]) -> Value {
        let read = self.give(zip).await;
        assert_eq!(read["state"], "ready", "{read:#}");
        self.start().await;
        let done = self.until(&["done", "failed", "paused"]).await;
        assert_eq!(
            (&done["state"], &done["problem"]),
            (&json!("done"), &Value::Null),
            "{done:#}"
        );
        done
    }

    /// Who wrote what in a channel, oldest first.
    pub async fn said(&self, channel: &str) -> Vec<(String, String)> {
        sqlx::query_as(
            "SELECT u.display_name, m.content FROM messages m
               JOIN channels c ON c.id = m.channel_id JOIN users u ON u.id = m.author_id
              WHERE c.name = ? AND m.deleted_at IS NULL ORDER BY m.seq",
        )
        .bind(channel)
        .fetch_all(&self.pool)
        .await
        .unwrap()
    }

    pub async fn count(&self, sql: &'static str) -> i64 {
        sqlx::query_scalar(sql).fetch_one(&self.pool).await.unwrap()
    }

    /// Whether the database or its log holds `text` anywhere, deleted rows as well.
    pub async fn database_holds(&self, text: &str) -> bool {
        let path: String =
            sqlx::query_scalar("SELECT file FROM pragma_database_list WHERE name = 'main'")
                .fetch_one(&self.pool)
                .await
                .unwrap();
        ["", "-wal"].iter().any(|end| {
            let bytes = std::fs::read(format!("{path}{end}")).unwrap_or_default();
            bytes
                .windows(text.len())
                .any(|part| part == text.as_bytes())
        })
    }

    pub fn left_files(&self) -> Vec<String> {
        let files = std::fs::read_dir(self.media.join("imports")).unwrap();
        let mut names: Vec<_> = files
            .map(|file| file.unwrap().file_name().to_string_lossy().into_owned())
            .collect();
        names.sort();
        names
    }
}

impl Desk {
    /// The copy says it is over a moment before its files go.
    pub async fn nothing_lies_around(&self) {
        let began = std::time::Instant::now();
        while !self.left_files().is_empty() {
            assert!(
                began.elapsed() < Duration::from_secs(10),
                "{:?}",
                self.left_files()
            );
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    }
}

/// How often the report tells of a kind of difference.
pub fn told(import: &Value, kind: &str) -> i64 {
    let found = import["report"]["differences"].as_array().unwrap().iter();
    let found = found.filter(|one| one["kind"] == kind);
    found.map(|one| one["count"].as_i64().unwrap()).sum()
}
