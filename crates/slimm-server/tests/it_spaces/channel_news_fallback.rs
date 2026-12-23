// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A channel written is told even when whether it is restricted cannot be read afterwards.

use serde_json::{Value, json};
use slimm_server::hub::{Event, Hub};
use tokio::sync::broadcast::Receiver;
use uuid::Uuid;

use crate::support::app::TestApp;
use crate::support::wait::TIMEOUT;

/// A deployment whose next write of a channel, `after` it, leaves the `@everyone` role unreadable.
async fn world(prefix: &str) -> (TestApp, Receiver<Event>) {
    let hub = Hub::new();
    let events = hub.subscribe();
    let app = TestApp::start_with(prefix, |state| state.hub(hub)).await;
    (app, events)
}

async fn break_reads(app: &TestApp, after: &str) {
    let trigger = format!(
        "CREATE TRIGGER boom AFTER {after} ON channels BEGIN \
         UPDATE roles SET name = CAST(x'ff' AS TEXT) WHERE is_everyone = 1; END"
    );
    sqlx::query(sqlx::AssertSqlSafe(trigger))
        .execute(&app.pool)
        .await
        .unwrap();
}

async fn call(app: &TestApp, method: &str, path: &str, body: Option<Value>) -> Value {
    let (status, said) = app.call(method, path, &app.admin.token, body).await;
    assert!(status.is_success(), "{method} {path} {status} {said}");
    said
}

/// The next news of `channel`, which says restricted although it is not: the read did fail.
async fn told(events: &mut Receiver<Event>, channel: &str) {
    let news = async {
        loop {
            match events.recv().await.unwrap() {
                Event::ChannelCreated(one, restricted) | Event::ChannelUpdated(one, restricted)
                    if one.id.to_string() == channel =>
                {
                    break restricted;
                }
                _ => {}
            }
        }
    };
    let restricted = tokio::time::timeout(TIMEOUT, news).await;
    assert_eq!(restricted.ok(), Some(true), "never told");
}

async fn lobby(app: &TestApp) -> String {
    let body = json!({"name": "lobby", "kind": "voice", "creates_rooms": true});
    let lobby = call(app, "POST", "/channels", Some(body)).await;
    format!("/channels/{}/voice/room", lobby["id"].as_str().unwrap())
}

fn id(channel: &Value) -> &str {
    channel["id"].as_str().unwrap()
}

#[tokio::test]
async fn a_new_channel_is_told() {
    let (app, mut events) = world("news-read-create").await;
    break_reads(&app, "INSERT").await;
    let made = call(&app, "POST", "/channels", Some(json!({"name": "a"}))).await;
    told(&mut events, id(&made)).await;
}

#[tokio::test]
async fn a_new_temporary_room_is_told() {
    let (app, mut events) = world("news-read-room").await;
    let room = lobby(&app).await;
    break_reads(&app, "INSERT").await;
    let made = call(&app, "POST", &room, None).await;
    told(&mut events, id(&made)).await;
}

#[tokio::test]
async fn a_renamed_temporary_room_is_told() {
    let (app, mut events) = world("news-read-rename").await;
    let room = lobby(&app).await;
    let made = call(&app, "POST", &room, None).await;
    let path = format!("/channels/{}/room", id(&made));
    while events.try_recv().is_ok() {}
    break_reads(&app, "UPDATE OF name").await;
    call(&app, "PATCH", &path, Some(json!({"name": "mine"}))).await;
    told(&mut events, id(&made)).await;
}

#[tokio::test]
async fn an_exported_board_is_told() {
    let (app, mut events) = world("news-read-export").await;
    let body = json!({"name": "board", "kind": "canvas"});
    let board = call(&app, "POST", "/channels", Some(body)).await;
    break_reads(&app, "INSERT").await;
    let copy = Uuid::now_v7().to_string();
    let path = format!("/channels/{}/canvas/export", id(&board));
    call(
        &app,
        "POST",
        &path,
        Some(json!({"id": copy, "name": "copy"})),
    )
    .await;
    told(&mut events, &copy).await;
}

#[tokio::test]
async fn a_room_renamed_by_an_account_deletion_is_told() {
    let (app, mut events) = world("news-read-account").await;
    let room = lobby(&app).await;
    let (status, made) = app.call("POST", &room, &app.member.token, None).await;
    assert!(status.is_success(), "{made}");
    while events.try_recv().is_ok() {}
    break_reads(&app, "UPDATE OF name").await;
    let path = format!("/members/{}/account", app.member.id);
    app.call("DELETE", &path, &app.admin.token, None).await;
    told(&mut events, id(&made)).await;
}
