// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An app launch is a message send underneath, so it must do what a send does
//! after the permission check: honour slow mode, advance the author's own read
//! marker, and tell a thread's parent its reply count moved. The controls pin
//! the same three behaviours on a plain send.
//!
//! The setup mirrors `tests/it_modules/apps.rs`.

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::db;
use slimm_server::hub::{Event, Hub, MessageEvent};
use slimm_server::permissions::Permissions;
use slimm_server::store::{
    InstallModuleRequest, ModuleExtensionPointSpec, ModulePermissionSpec, ModuleRuntimeLimits,
    Store, User,
};
use tower::ServiceExt;
use uuid::Uuid;

use crate::support;
use support::app::json_body;
use support::wasm_fixtures::{canned_ok_wasm, sha256_hex};

async fn store(name: &str) -> (Store, support::TestDbGuard) {
    let (s, _path, guard) = store_with_path(name).await;
    (s, guard)
}

async fn store_with_path(name: &str) -> (Store, String, support::TestDbGuard) {
    let (path, guard) = support::TestDbGuard::new(name);
    let config = Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..Config::default()
    };
    let pool = db::connect(&config).await.expect("connect + migrate");
    (Store::new(pool), config.database_path.clone(), guard)
}

fn app(store: Store) -> Router {
    app_with_hub(store, Hub::new())
}

fn app_with_hub(store: Store, hub: Hub) -> Router {
    support::app::builder(store).hub(hub).router()
}

/// The launcher: a member who clears VIEW_CHANNEL and SEND_MESSAGES through the
/// default `everyone` role. That role carries no module permission, so a
/// launch's module gate (decision 0021) is exercised on its own.
async fn member(s: &Store) -> User {
    let view_send = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    s.create_role("everyone", view_send, true).await.unwrap();
    s.create_user("nia", "Nia").await.unwrap()
}

/// Installs `widget` with a `surf` command and an `app` extension point that
/// launches it, both gated on the `play` permission.
pub(crate) async fn install(s: &Store, enabled: bool) {
    let wasm = canned_ok_wasm("done");
    let sha256 = sha256_hex(&wasm);
    s.install_module_with_artifact(
        InstallModuleRequest {
            id: "widget",
            name: "Widget",
            version: "0.1.0",
            artifact_sha256: &sha256,
            approved_capabilities: &[],
            runtime_limits: &ModuleRuntimeLimits::default(),
            permissions: &[ModulePermissionSpec {
                key: "play",
                name: "Play the widget",
                description: "launch and play it",
            }],
            extension_points: &[
                ModuleExtensionPointSpec {
                    kind: "command",
                    name: "surf",
                    description: Some("draws a surface"),
                    permission: Some("play"),
                    command: None,
                    language: None,
                },
                ModuleExtensionPointSpec {
                    kind: "app",
                    name: "Widget",
                    description: Some("Launch the widget in chat"),
                    permission: Some("play"),
                    command: Some("surf"),
                    language: None,
                },
            ],
        },
        &wasm,
    )
    .await
    .unwrap();
    if enabled {
        s.set_module_enabled("widget", true).await.unwrap();
    }
}

/// Grants `widget:play` to a fresh role and assigns it to `user`.
pub(crate) async fn grant_play(s: &Store, user: &User) {
    let role = s
        .create_role("players", Permissions::NONE, false)
        .await
        .unwrap();
    s.assign_role(user.id, role).await.unwrap();
    s.grant_module_permission(role, "widget", "play")
        .await
        .unwrap();
}

fn post(uri: &str, token: &str, body: Value) -> Request<Body> {
    Request::builder()
        .method("POST")
        .uri(uri)
        .header("authorization", format!("Bearer {token}"))
        .header("content-type", "application/json")
        .body(Body::from(body.to_string()))
        .unwrap()
}

fn launch(channel: &str, token: &str, caption: &str) -> Request<Body> {
    launch_with_id(channel, token, caption, &Uuid::now_v7().to_string())
}

fn launch_with_id(channel: &str, token: &str, caption: &str, id: &str) -> Request<Body> {
    post(
        &format!("/channels/{channel}/messages/apps"),
        token,
        json!({
            "id": id,
            "content": caption,
            "module_id": "widget",
            "command": "surf",
        }),
    )
}

fn plain(channel: &str, token: &str) -> Request<Body> {
    post(
        &format!("/channels/{channel}/messages"),
        token,
        json!({"id": Uuid::now_v7().to_string(), "content": "plain"}),
    )
}

fn drain(rx: &mut tokio::sync::broadcast::Receiver<Event>) -> (bool, bool) {
    let (mut read, mut thread) = (false, false);
    while let Ok(ev) = rx.try_recv() {
        match ev {
            Event::ReadStateChanged { .. } => read = true,
            Event::Message(MessageEvent::ThreadUpdated { .. }) => thread = true,
            _ => {}
        }
    }
    (read, thread)
}

async fn open_thread(router: &Router, channel: &str, tok: &str) -> String {
    let root = Uuid::now_v7().to_string();
    let sent = router
        .clone()
        .oneshot(post(
            &format!("/channels/{channel}/messages"),
            tok,
            json!({"id": root, "content": "root"}),
        ))
        .await
        .unwrap();
    assert_eq!(sent.status(), StatusCode::OK);
    let opened = router
        .clone()
        .oneshot(post(
            &format!("/channels/{channel}/messages/{root}/thread"),
            tok,
            json!({}),
        ))
        .await
        .unwrap();
    assert_eq!(opened.status(), StatusCode::OK);
    json_body(opened).await["id"].as_str().unwrap().to_owned()
}

#[tokio::test]
async fn control_plain_send_does_all_three_things() {
    let (s, _guard) = store("slimm-apps-post-send-control").await;
    let user = member(&s).await;
    let channel = s.create_channel("general", "text").await.unwrap();
    s.update_channel_slow_mode(channel.id, 60).await.unwrap();
    let token = s.open_session(user.id, "phone").await.unwrap();
    let tok = token.access_token.as_str();
    let hub = Hub::new();
    let router = app_with_hub(s, hub.clone());
    let mut rx = hub.subscribe();
    let c = channel.id.to_string();
    assert_eq!(
        router
            .clone()
            .oneshot(plain(&c, tok))
            .await
            .unwrap()
            .status(),
        StatusCode::OK
    );
    assert!(
        drain(&mut rx).0,
        "control: a plain send advances the read marker"
    );
    assert_eq!(
        router
            .clone()
            .oneshot(plain(&c, tok))
            .await
            .unwrap()
            .status(),
        StatusCode::TOO_MANY_REQUESTS
    );
}

#[tokio::test]
async fn control_plain_thread_reply_updates_the_parent() {
    let (s, _guard) = store("slimm-apps-post-send-control2").await;
    let user = member(&s).await;
    let channel = s.create_channel("general", "text").await.unwrap();
    let token = s.open_session(user.id, "phone").await.unwrap();
    let tok = token.access_token.as_str();
    let hub = Hub::new();
    let router = app_with_hub(s, hub.clone());
    let thread_id = open_thread(&router, &channel.id.to_string(), tok).await;
    let mut rx = hub.subscribe();
    assert_eq!(
        router
            .clone()
            .oneshot(plain(&thread_id, tok))
            .await
            .unwrap()
            .status(),
        StatusCode::OK
    );
    assert!(
        drain(&mut rx).1,
        "control: a plain thread reply publishes ThreadUpdated"
    );
}

#[tokio::test]
async fn app_launch_respects_slow_mode() {
    let (s, _guard) = store("slimm-apps-post-send-slow").await;
    let user = member(&s).await;
    install(&s, true).await;
    grant_play(&s, &user).await;
    let channel = s.create_channel("general", "text").await.unwrap();
    s.update_channel_slow_mode(channel.id, 60).await.unwrap();
    let token = s.open_session(user.id, "phone").await.unwrap();
    let tok = token.access_token.as_str();
    let router = app(s);
    let c = channel.id.to_string();
    let a = router.clone().oneshot(launch(&c, tok, "a")).await.unwrap();
    assert_eq!(a.status(), StatusCode::OK);
    let b = router.clone().oneshot(launch(&c, tok, "b")).await.unwrap();
    assert_eq!(
        b.status(),
        StatusCode::TOO_MANY_REQUESTS,
        "second app launch inside a 60s slow mode window"
    );
}

#[tokio::test]
async fn app_launch_advances_the_authors_read_marker() {
    let (s, _guard) = store("slimm-apps-post-send-read").await;
    let user = member(&s).await;
    install(&s, true).await;
    grant_play(&s, &user).await;
    let channel = s.create_channel("general", "text").await.unwrap();
    let token = s.open_session(user.id, "phone").await.unwrap();
    let hub = Hub::new();
    let router = app_with_hub(s, hub.clone());
    let mut rx = hub.subscribe();
    let r = router
        .oneshot(launch(
            &channel.id.to_string(),
            token.access_token.as_str(),
            "x",
        ))
        .await
        .unwrap();
    assert_eq!(r.status(), StatusCode::OK);
    assert!(
        drain(&mut rx).0,
        "launching an app must advance the author's own read marker like a send does"
    );
}

#[tokio::test]
async fn app_launch_in_a_thread_updates_the_parent_reply_count() {
    let (s, _guard) = store("slimm-apps-post-send-thread").await;
    let user = member(&s).await;
    install(&s, true).await;
    grant_play(&s, &user).await;
    let channel = s.create_channel("general", "text").await.unwrap();
    let token = s.open_session(user.id, "phone").await.unwrap();
    let tok = token.access_token.as_str();
    let hub = Hub::new();
    let router = app_with_hub(s, hub.clone());
    let thread_id = open_thread(&router, &channel.id.to_string(), tok).await;
    let mut rx = hub.subscribe();
    let r = router
        .clone()
        .oneshot(launch(&thread_id, tok, "x"))
        .await
        .unwrap();
    assert_eq!(r.status(), StatusCode::OK);
    assert!(
        drain(&mut rx).1,
        "an app launched in a thread must publish ThreadUpdated for the parent"
    );
}

#[tokio::test]
async fn a_retried_app_launch_is_not_refused_by_slow_mode() {
    let (s, _guard) = store("slimm-apps-post-send-retry").await;
    let user = member(&s).await;
    install(&s, true).await;
    grant_play(&s, &user).await;
    let channel = s.create_channel("general", "text").await.unwrap();
    s.update_channel_slow_mode(channel.id, 60).await.unwrap();
    let token = s.open_session(user.id, "phone").await.unwrap();
    let tok = token.access_token.as_str();
    let router = app(s);
    let c = channel.id.to_string();
    let id = Uuid::now_v7().to_string();
    let first = router
        .clone()
        .oneshot(launch_with_id(&c, tok, "a", &id))
        .await
        .unwrap();
    assert_eq!(first.status(), StatusCode::OK);
    let retry = router
        .clone()
        .oneshot(launch_with_id(&c, tok, "a", &id))
        .await
        .unwrap();
    assert_eq!(
        retry.status(),
        StatusCode::OK,
        "an idempotent retry inside the window"
    );
}

/// The early read alone cannot hold the window: parallel launches all pass it before any commits.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn parallel_app_launches_pass_slow_mode_only_once() {
    let (s, _guard) = store("slimm-apps-post-send-parallel").await;
    let user = member(&s).await;
    install(&s, true).await;
    grant_play(&s, &user).await;
    let channel = s.create_channel("general", "text").await.unwrap();
    s.update_channel_slow_mode(channel.id, 60).await.unwrap();
    let token = s.open_session(user.id, "phone").await.unwrap();
    let router = app(s);
    let c = channel.id.to_string();
    let mut handles = Vec::new();
    for i in 0..8 {
        let router = router.clone();
        let req = launch(&c, token.access_token.as_str(), &format!("p{i}"));
        handles.push(tokio::spawn(async move {
            router.oneshot(req).await.unwrap().status()
        }));
    }
    let mut passed = 0;
    for handle in handles {
        passed += usize::from(handle.await.unwrap() == StatusCode::OK);
    }
    assert_eq!(passed, 1, "exactly one of 8 parallel launches may pass");
}

fn created_frames(rx: &mut tokio::sync::broadcast::Receiver<Event>) -> usize {
    let mut n = 0;
    while let Ok(ev) = rx.try_recv() {
        if matches!(ev, Event::Message(MessageEvent::Created { .. })) {
            n += 1;
        }
    }
    n
}

/// A failing lookup after the launch committed must not turn it into a 500 whose
/// retry sees the message as already sent and never announces it.
#[tokio::test]
async fn a_failing_post_commit_lookup_does_not_lose_the_live_frame() {
    let (s, path, _guard) = store_with_path("slimm-apps-post-send-lookup").await;
    let user = member(&s).await;
    install(&s, true).await;
    grant_play(&s, &user).await;
    let channel = s.create_channel("general", "text").await.unwrap();
    let token = s.open_session(user.id, "phone").await.unwrap();
    let tok = token.access_token.as_str();
    let hub = Hub::new();
    let router = app_with_hub(s.clone(), hub.clone());
    let mut rx = hub.subscribe();
    let c = channel.id.to_string();
    let id = Uuid::now_v7().to_string();

    let side = sqlx::SqlitePool::connect(&format!("sqlite:{path}"))
        .await
        .unwrap();
    sqlx::query("ALTER TABLE code_runs RENAME TO code_runs_away")
        .execute(&side)
        .await
        .unwrap();
    let first = router
        .clone()
        .oneshot(launch_with_id(&c, tok, "a", &id))
        .await
        .unwrap();
    let first_status = first.status();
    sqlx::query("ALTER TABLE code_runs_away RENAME TO code_runs")
        .execute(&side)
        .await
        .unwrap();

    let retry = router
        .clone()
        .oneshot(launch_with_id(&c, tok, "a", &id))
        .await
        .unwrap();
    assert_eq!(retry.status(), StatusCode::OK, "retry");
    let published = created_frames(&mut rx);
    assert_eq!(
        (first_status, published),
        (StatusCode::OK, 1),
        "the stored launch must answer 200 and publish exactly one MessageCreated"
    );
}

#[tokio::test]
async fn an_over_long_launch_caption_names_how_far_over_it_is() {
    let (s, _guard) = store("slimm-apps-post-send-caption").await;
    let user = member(&s).await;
    install(&s, true).await;
    grant_play(&s, &user).await;
    let channel = s.create_channel("general", "text").await.unwrap();
    let token = s.open_session(user.id, "phone").await.unwrap();
    let router = app(s);
    let caption = "x".repeat(4001);
    let response = router
        .oneshot(launch(
            &channel.id.to_string(),
            &token.access_token,
            &caption,
        ))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::BAD_REQUEST);
    let error = json_body(response).await["error"]
        .as_str()
        .unwrap()
        .to_owned();
    assert!(error.contains("1 character over"), "{error}");
}

/// An ordinary send marks its answer deleted; without the mark an app is handed an empty message.
#[tokio::test]
async fn a_launch_retried_after_the_delete_says_that_it_is_deleted() {
    let (s, _guard) = store("slimm-apps-tail-gone").await;
    let nia = member(&s).await;
    install(&s, true).await;
    grant_play(&s, &nia).await;
    let channel = s.create_channel("general", "text").await.unwrap();
    let token = s.open_session(nia.id, "cli").await.unwrap().access_token;
    let router = app(s.clone());
    let id = Uuid::now_v7();
    let again = || launch_with_id(&channel.id.to_string(), &token, "my words", &id.to_string());
    let first = router.clone().oneshot(again()).await.unwrap();
    assert_eq!(first.status(), StatusCode::OK);
    let gone = slimm_server::ids::MessageId(id);
    s.delete_message(gone, nia.id).await.unwrap();
    let answer = json_body(router.oneshot(again()).await.unwrap()).await;
    assert_eq!(answer["content"], "", "{answer}");
    assert!(answer["app_surface"].is_null(), "{answer}");
    assert_eq!(answer["deleted"], true, "{answer}");
}
