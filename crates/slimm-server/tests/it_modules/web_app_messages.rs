// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The message that launches a web app is temporary (decision 0149): it goes ten minutes after
//! the last player left, through the ordinary delete, and a second launch joins the first.

use axum::body::Body;
use axum::http::Request;
use serde_json::{Value, json};
use slimm_server::http::web_relay::Timing;
use slimm_server::http::{WEB_APP_MESSAGE_IDLE_MS, sweep_web_app_messages_at};
use slimm_server::hub::{Event, MessageEvent};
use slimm_server::ids::MessageId;
use slimm_server::store::{
    InstallModuleRequest, ModuleExtensionPointSpec, ModulePermissionSpec, ModuleRuntimeLimits,
    NewMessage,
};
use tower::ServiceExt;
use uuid::Uuid;

use crate::support::app::json_body;
use crate::support::wasm_fixtures::{canned_ok_wasm, sha256_hex};
use crate::support::web_app_world::{Arena, Member, arena, install_app_with, vanish};

const POINTS: [ModuleExtensionPointSpec<'static>; 2] = [
    ModuleExtensionPointSpec {
        kind: "command",
        name: "run",
        description: Some("runs it"),
        permission: Some("play"),
        command: None,
        language: None,
    },
    ModuleExtensionPointSpec {
        kind: "app",
        name: "arena",
        description: Some("launch it"),
        permission: Some("play"),
        command: Some("run"),
        language: None,
    },
];

async fn launcher(name: &str) -> (Arena, Member) {
    let a = arena(name, 12).await;
    install_app_with(&a.w, "arena", 12, None, &POINTS).await;
    a.w.store
        .grant_module_permission(a.w.everyone, "arena", "play")
        .await
        .unwrap();
    let ann = a.member("ann").await;
    (a, ann)
}

async fn launch(a: &Arena, who: &Member) -> Value {
    let request = Request::builder()
        .method("POST")
        .uri(format!("/channels/{}/messages/apps", a.channel))
        .header("authorization", format!("Bearer {}", who.token))
        .header("content-type", "application/json")
        .body(Body::from(
            json!({"id": Uuid::now_v7().to_string(), "module_id": "arena", "command": "run"})
                .to_string(),
        ))
        .unwrap();
    let response = a.w.router.clone().oneshot(request).await.unwrap();
    assert_eq!(response.status(), 200);
    json_body(response).await
}

fn id_of(message: &Value) -> MessageId {
    MessageId(message["id"].as_str().unwrap().parse().unwrap())
}

async fn alive(a: &Arena, id: MessageId) -> bool {
    a.w.store.message(id).await.unwrap().is_some()
}

async fn sweep(a: &Arena, ahead_ms: i64) -> usize {
    sweep_web_app_messages_at(&a.w.state, now_ms() + ahead_ms)
        .await
        .unwrap()
}

fn now_ms() -> i64 {
    i64::try_from(
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_millis(),
    )
    .unwrap()
}

const PAST: i64 = WEB_APP_MESSAGE_IDLE_MS + 1_000;
const NOT_YET: i64 = WEB_APP_MESSAGE_IDLE_MS - 60_000;

#[tokio::test]
async fn a_second_launch_joins_the_message_still_up() {
    let (a, ann) = launcher("slimm-wam-join").await;
    let bo = a.member("bo").await;
    let first = launch(&a, &ann).await;
    let second = launch(&a, &bo).await;
    assert_eq!(first["id"], second["id"]);
    assert_eq!(second["app_surface"]["module_id"], "arena");
}

#[tokio::test]
async fn a_launch_after_the_message_went_posts_a_new_one() {
    let (a, ann) = launcher("slimm-wam-again").await;
    let first = launch(&a, &ann).await;
    assert_eq!(sweep(&a, PAST).await, 1);
    let second = launch(&a, &ann).await;
    assert_ne!(first["id"], second["id"]);
}

fn seconds(ms: u64) -> std::time::Duration {
    std::time::Duration::from_millis(ms)
}

/// Leaves the room for good: the connection drops and the short resume window runs out.
async fn leave(a: &Arena, who: &Member) {
    a.w.state.dock.web_relay().set_timing(Timing {
        resume_window: seconds(100),
        ..Timing::default()
    });
    let (ws, _) = a.join(who).await;
    vanish(ws);
    tokio::time::sleep(seconds(400)).await;
}

async fn side_pool(a: &Arena) -> sqlx::SqlitePool {
    sqlx::SqlitePool::connect(&format!("sqlite:{}", a.w.db_path))
        .await
        .unwrap()
}

#[tokio::test]
async fn the_message_goes_ten_minutes_after_the_last_player_left() {
    let (a, ann) = launcher("slimm-wam-idle").await;
    let id = id_of(&launch(&a, &ann).await);
    let mut events = a.w.hub.subscribe();
    leave(&a, &ann).await;

    assert_eq!(sweep(&a, NOT_YET).await, 0);
    assert!(alive(&a, id).await);
    assert_eq!(sweep(&a, PAST).await, 1);
    assert!(!alive(&a, id).await);

    let mut told = false;
    while let Ok(event) = events.try_recv() {
        told |= matches!(event, Event::Message(MessageEvent::Deleted { message_id, .. }) if message_id == id);
    }
    assert!(told, "clients are told like any delete");
    let audit: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM moderation_audit_log")
        .fetch_one(&side_pool(&a).await)
        .await
        .unwrap();
    assert_eq!(audit, 0, "nobody is blamed for it");
}

#[tokio::test]
async fn somebody_joining_again_starts_the_ten_minutes_over() {
    let (a, ann) = launcher("slimm-wam-reset").await;
    let id = id_of(&launch(&a, &ann).await);
    leave(&a, &ann).await;
    leave(&a, &ann).await;
    assert_eq!(sweep(&a, NOT_YET).await, 0);
    assert!(alive(&a, id).await);
}

#[tokio::test]
async fn nothing_goes_while_someone_is_in_or_inside_the_reconnect_grace() {
    let (a, ann) = launcher("slimm-wam-occupied").await;
    let id = id_of(&launch(&a, &ann).await);
    let (ws, _) = a.join(&ann).await;
    assert_eq!(sweep(&a, PAST * 3).await, 0, "someone is playing");
    vanish(ws);
    tokio::time::sleep(seconds(300)).await;
    assert_eq!(
        sweep(&a, PAST * 3).await,
        0,
        "a dropped seat is not a departure"
    );
    assert!(alive(&a, id).await);
}

#[tokio::test]
async fn after_a_restart_an_old_message_counts_as_idle_from_the_start() {
    let (a, ann) = launcher("slimm-wam-restart").await;
    let id = id_of(&launch(&a, &ann).await);
    let long_ago = now_ms() - 3 * 60 * 60 * 1000;
    sqlx::query("UPDATE messages SET created_at = ? WHERE id = ?")
        .bind(long_ago)
        .bind(id)
        .execute(&side_pool(&a).await)
        .await
        .unwrap();
    assert_eq!(sweep(&a, 0).await, 0, "never removed at once");
    assert_eq!(sweep(&a, NOT_YET).await, 0);
    assert_eq!(sweep(&a, PAST).await, 1);
}

#[tokio::test]
async fn a_pinned_message_stays() {
    let (a, ann) = launcher("slimm-wam-pinned").await;
    let id = id_of(&launch(&a, &ann).await);
    a.w.store
        .pin_message(a.channel, id, ann.user)
        .await
        .unwrap();
    assert_eq!(sweep(&a, PAST).await, 0);
    assert!(alive(&a, id).await);
}

#[tokio::test]
async fn a_message_with_a_reply_stays() {
    let (a, ann) = launcher("slimm-wam-replied").await;
    let id = id_of(&launch(&a, &ann).await);
    a.w.store
        .send_message(NewMessage {
            channel_id: a.channel,
            author_id: ann.user,
            id: MessageId(Uuid::now_v7()),
            content: "join me",
            attachment_ids: &[],
            spoiler_ids: &[],
            reply_to_id: Some(id),
            forward: None,
        })
        .await
        .unwrap();
    assert_eq!(sweep(&a, PAST).await, 0);
    assert!(alive(&a, id).await);
}

#[tokio::test]
async fn a_message_that_only_mentions_the_module_stays() {
    let (a, ann) = launcher("slimm-wam-mention").await;
    let id = MessageId(Uuid::now_v7());
    a.w.store
        .send_message(NewMessage {
            channel_id: a.channel,
            author_id: ann.user,
            id,
            content: "/arena is fun",
            attachment_ids: &[],
            spoiler_ids: &[],
            reply_to_id: None,
            forward: None,
        })
        .await
        .unwrap();
    assert_eq!(sweep(&a, PAST).await, 0);
    assert!(alive(&a, id).await);
}

#[tokio::test]
async fn an_app_without_a_web_page_is_left_alone() {
    let (a, ann) = launcher("slimm-wam-plain").await;
    let wasm = canned_ok_wasm("hi");
    let points = [
        ModuleExtensionPointSpec {
            kind: "command",
            name: "run",
            description: Some("runs it"),
            permission: Some("play"),
            command: None,
            language: None,
        },
        ModuleExtensionPointSpec {
            kind: "app",
            name: "plain",
            description: Some("launch it"),
            permission: Some("play"),
            command: Some("run"),
            language: None,
        },
    ];
    a.w.store
        .install_module_with_artifact(
            InstallModuleRequest {
                id: "plain",
                name: "Plain",
                version: "0.1.0",
                artifact_sha256: &sha256_hex(&wasm),
                approved_capabilities: &[],
                runtime_limits: &ModuleRuntimeLimits::default(),
                permissions: &[ModulePermissionSpec {
                    key: "play",
                    name: "Play",
                    description: "play it",
                }],
                extension_points: &points,
            },
            &wasm,
        )
        .await
        .unwrap();
    a.w.store.set_module_enabled("plain", true).await.unwrap();
    a.w.store
        .grant_module_permission(a.w.everyone, "plain", "play")
        .await
        .unwrap();
    let mut posted = Vec::new();
    for _ in 0..2 {
        let request = Request::builder()
            .method("POST")
            .uri(format!("/channels/{}/messages/apps", a.channel))
            .header("authorization", format!("Bearer {}", ann.token))
            .header("content-type", "application/json")
            .body(Body::from(
                json!({"id": Uuid::now_v7().to_string(), "module_id": "plain", "command": "run"})
                    .to_string(),
            ))
            .unwrap();
        let response = a.w.router.clone().oneshot(request).await.unwrap();
        assert_eq!(response.status(), 200);
        posted.push(id_of(&json_body(response).await));
    }
    assert_ne!(
        posted[0], posted[1],
        "an app without a page posts each time"
    );
    assert_eq!(sweep(&a, PAST).await, 0);
    assert!(alive(&a, posted[0]).await);
}

#[tokio::test]
async fn discovery_says_which_apps_carry_a_web_app() {
    let (a, ann) = launcher("slimm-wam-discovery").await;
    let request = Request::builder()
        .uri("/modules/apps")
        .header("authorization", format!("Bearer {}", ann.token))
        .body(Body::empty())
        .unwrap();
    let response = a.w.router.clone().oneshot(request).await.unwrap();
    let body = json_body(response).await;
    assert_eq!(body[0]["module_id"], "arena");
    assert_eq!(body[0]["web_app"], true);
}

#[tokio::test]
async fn a_message_that_goes_from_a_thread_moves_the_reply_count() {
    let (mut a, ann) = launcher("slimm-wam-thread").await;
    let root = MessageId(Uuid::now_v7());
    let plain = NewMessage::plain(a.channel, ann.user, root, "root");
    a.w.store.send_message(plain).await.unwrap();
    let uri = format!("/channels/{}/messages/{root}/thread", a.channel);
    let request = Request::builder()
        .method("POST")
        .uri(uri)
        .header("authorization", format!("Bearer {}", ann.token))
        .body(Body::empty())
        .unwrap();
    let opened = a.w.router.clone().oneshot(request).await.unwrap();
    let thread = json_body(opened).await["id"].as_str().unwrap().to_owned();
    a.channel = slimm_server::ids::ChannelId(thread.parse().unwrap());
    let id = id_of(&launch(&a, &ann).await);

    let mut events = a.w.hub.subscribe();
    assert_eq!(sweep(&a, PAST).await, 1);
    assert!(!alive(&a, id).await);
    let mut told = None;
    while let Ok(event) = events.try_recv() {
        if let Event::Message(MessageEvent::ThreadUpdated { reply_count, .. }) = event {
            told = Some(reply_count);
        }
    }
    assert_eq!(told, Some(0), "open clients keep the old reply count");
}
