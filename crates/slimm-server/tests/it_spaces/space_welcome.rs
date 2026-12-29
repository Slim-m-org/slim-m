// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The optional welcome message posted when a member joins.

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::hub::{Event, Hub, MessageEvent};
use slimm_server::permissions::Permissions;
use slimm_server::push::PushSender;

use crate::support;
use support::app::call_as as call;
use support::overwrite_harness::{app, general_channel_id, new_store, register};

pub(super) async fn join(
    router: &Router,
    store: &slimm_server::store::Store,
    root: &str,
    name: &str,
) -> (String, String) {
    let (_, invite) = call(router, "POST", "/invites", root, Some(json!({}))).await;
    let code = invite["code"].as_str().unwrap().to_owned();
    let (token, _) = register(store, name).await;
    let (status, _) = call(
        router,
        "POST",
        &format!("/invites/{code}/redeem"),
        &token,
        None,
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    (code, token)
}

pub(super) async fn messages(router: &Router, root: &str, channel: &str) -> Vec<Value> {
    let (_, body) = call(
        router,
        "GET",
        &format!("/channels/{channel}/messages"),
        root,
        None,
    )
    .await;
    body.as_array().cloned().unwrap_or_default()
}

#[tokio::test]
async fn nothing_is_posted_until_an_admin_turns_the_welcome_on() {
    let (store, _guard) = new_store("slimm-welcome-off").await;
    let (root, _) = register(&store, "root").await;
    let general = general_channel_id(&store).await;
    let router = app(store.clone());

    let (_, settings) = call(&router, "GET", "/space/settings", &root, None).await;
    assert_eq!(settings["welcome_enabled"], false);
    join(&router, &store, &root, "sam").await;
    assert!(messages(&router, &root, &general).await.is_empty());
}

#[tokio::test]
async fn a_join_posts_one_welcome_naming_the_member_and_the_space() {
    let (store, _guard) = new_store("slimm-welcome-on").await;
    let (root, _) = register(&store, "root").await;
    let general = general_channel_id(&store).await;
    let router = app(store.clone());

    let (status, settings) = call(
        &router,
        "PATCH",
        "/space/settings",
        &root,
        Some(json!({
            "welcome_enabled": true,
            "welcome_channel_id": general,
            "welcome_message": "Hello {user}, welcome to {space}",
        })),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{settings}");
    assert_eq!(settings["welcome_channel_id"], general);

    let (code, token) = join(&router, &store, &root, "sam").await;
    let posted = messages(&router, &root, &general).await;
    assert_eq!(posted.len(), 1, "{posted:?}");
    let content = posted[0]["content"].as_str().unwrap();
    assert!(content.starts_with("Hello @sam, welcome to "), "{content}");

    // A retried redeem is not a new join.
    let _ = call(
        &router,
        "POST",
        &format!("/invites/{code}/redeem"),
        &token,
        None,
    )
    .await;
    assert_eq!(messages(&router, &root, &general).await.len(), 1);
}

/// Nobody is woken for it and no thread counts it; whoever has the channel open sees it at once.
#[tokio::test]
async fn a_welcome_is_told_to_open_clients_and_wakes_nobody() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-welcome-told").await;
    let (root, _) = register(&store, "root").await;
    let general = general_channel_id(&store).await;
    let config = Config {
        push_relay_url: Some("http://127.0.0.1:9".to_owned()),
        push_relay_key: Some("nobody-listens".to_owned()),
        ..Config::default()
    };
    let hub = Hub::new();
    let router = support::app::builder(store.clone())
        .hub(hub.clone())
        .push(PushSender::new(&config).unwrap())
        .router();
    let on = json!({ "welcome_enabled": true, "welcome_channel_id": general });
    let (status, body) = call(&router, "PATCH", "/space/settings", &root, Some(on)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let mut events = hub.subscribe();
    let owed = "CREATE TABLE owed (id BLOB);
        CREATE TRIGGER owed AFTER INSERT ON push_outbox BEGIN
            INSERT INTO owed VALUES (NEW.message_id);
        END;";
    sqlx::raw_sql(owed).execute(&pool).await.unwrap();
    join(&router, &store, &root, "sam").await;
    let mut told = Vec::new();
    while let Ok(event) = events.try_recv() {
        match event {
            Event::Message(MessageEvent::Created { .. }) => told.push("created"),
            Event::Message(_) => told.push("another message event"),
            Event::ReadStateChanged { .. } => told.push("read"),
            _ => {}
        }
    }
    assert_eq!(told, ["created"]);
    let owed: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM owed")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(owed, 0);
}

#[tokio::test]
async fn an_empty_message_turns_on_and_posts_the_default_welcome() {
    let (store, _guard) = new_store("slimm-welcome-default").await;
    let (root, _) = register(&store, "root").await;
    let general = general_channel_id(&store).await;
    let router = app(store.clone());

    let (status, settings) = call(
        &router,
        "PATCH",
        "/space/settings",
        &root,
        Some(json!({
            "welcome_enabled": true,
            "welcome_channel_id": general,
            "welcome_message": "  ",
        })),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{settings}");
    assert_eq!(settings["welcome_message"], "");

    let default = settings["welcome_default_message"]
        .as_str()
        .expect("settings carry the default welcome");
    let expected = default
        .replace("{space}", settings["name"].as_str().unwrap())
        .replace("{user}", "@sam");

    join(&router, &store, &root, "sam").await;
    let posted = messages(&router, &root, &general).await;
    assert_eq!(posted[0]["content"], expected);
}

#[tokio::test]
async fn a_welcome_needs_a_text_channel_to_turn_on() {
    let (store, _guard) = new_store("slimm-welcome-validate").await;
    let (root, _) = register(&store, "root").await;
    let general = general_channel_id(&store).await;
    let router = app(store);

    let (status, _) = call(
        &router,
        "PATCH",
        "/space/settings",
        &root,
        Some(json!({"welcome_enabled": true})),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);

    let (_, voice) = call(
        &router,
        "POST",
        "/channels",
        &root,
        Some(json!({"name": "talk", "kind": "voice"})),
    )
    .await;
    let (status, _) = call(
        &router,
        "PATCH",
        "/space/settings",
        &root,
        Some(json!({"welcome_channel_id": voice["id"]})),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);

    let too_long = "x".repeat(501);
    let (status, _) = call(
        &router,
        "PATCH",
        "/space/settings",
        &root,
        Some(json!({"welcome_message": too_long})),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);

    let (status, _) = call(
        &router,
        "PATCH",
        "/space/settings",
        &root,
        Some(json!({"welcome_channel_id": general, "welcome_message": "hi", "welcome_enabled": true})),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let (status, cleared) = call(
        &router,
        "PATCH",
        "/space/settings",
        &root,
        Some(json!({"welcome_channel_id": "", "welcome_enabled": false})),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert!(cleared["welcome_channel_id"].is_null());
}

#[tokio::test]
async fn only_an_admin_can_change_the_welcome() {
    let (store, _guard) = new_store("slimm-welcome-gate").await;
    let (_root, _) = register(&store, "root").await;
    let (member, _) = register(&store, "member").await;
    let router = app(store);

    let (status, _) = call(
        &router,
        "PATCH",
        "/space/settings",
        &member,
        Some(json!({"welcome_message": "hi"})),
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

/// The welcome carries a manager's words, so it goes only where they could post themselves.
#[tokio::test]
async fn a_manager_cannot_point_the_welcome_at_a_channel_they_cannot_see_or_at_a_thread() {
    let (store, _guard) = new_store("slimm-welcome-hidden").await;
    let (root, _) = register(&store, "root").await;
    let general = general_channel_id(&store).await;
    let router = app(store.clone());
    let hidden = json!({"name": "staff", "restricted": true});
    let (_, hidden) = call(&router, "POST", "/channels", &root, Some(hidden)).await;
    let hidden = hidden["id"].as_str().unwrap();
    let role = json!({"name": "managers", "permissions": Permissions::MANAGE_SERVER.bits()});
    let (_, role) = call(&router, "POST", "/roles", &root, Some(role)).await;
    let (manager, manager_id) = register(&store, "manager").await;
    let grant = format!(
        "/members/{manager_id}/roles/{}",
        role["id"].as_str().unwrap()
    );
    let (status, _) = call(&router, "PUT", &grant, &root, None).await;
    assert!(status.is_success());
    let id = uuid::Uuid::now_v7().to_string();
    let said = json!({"id": id, "content": "hello"});
    let uri = format!("/channels/{general}/messages");
    call(&router, "POST", &uri, &root, Some(said)).await;
    let uri = format!("/channels/{general}/messages/{id}/thread");
    let (_, thread) = call(&router, "POST", &uri, &root, Some(json!({}))).await;
    let thread = thread["id"].as_str().expect("a thread");

    let welcome = |channel: &str| json!({"welcome_enabled": true, "welcome_channel_id": channel, "welcome_message": "psst {user}"});
    let nowhere = uuid::Uuid::now_v7().to_string();
    let unknown = call(
        &router,
        "PATCH",
        "/space/settings",
        &manager,
        Some(welcome(&nowhere)),
    )
    .await;
    assert_eq!(unknown.0, StatusCode::BAD_REQUEST, "{}", unknown.1);
    for (what, channel) in [("a hidden channel", hidden), ("a thread", thread)] {
        let refused = call(
            &router,
            "PATCH",
            "/space/settings",
            &manager,
            Some(welcome(channel)),
        )
        .await;
        assert_eq!(refused, unknown, "{what} answers like no channel");
    }
    join(&router, &store, &root, "sam").await;
    assert!(messages(&router, &root, hidden).await.is_empty());

    let (status, body) = call(
        &router,
        "PATCH",
        "/space/settings",
        &manager,
        Some(welcome(&general)),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

#[tokio::test]
async fn a_welcome_can_be_switched_off_after_its_channel_was_deleted() {
    let (store, _guard) = new_store("slimm-welcome-stale").await;
    let (root, _) = register(&store, "root").await;
    let router = app(store);
    let (_, made) = call(
        &router,
        "POST",
        "/channels",
        &root,
        Some(json!({"name": "hello"})),
    )
    .await;
    let stale = made["id"].as_str().unwrap().to_owned();
    let (status, _) = call(
        &router,
        "PATCH",
        "/space/settings",
        &root,
        Some(
            json!({"welcome_channel_id": stale, "welcome_message": "hi", "welcome_enabled": true}),
        ),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let (status, _) = call(
        &router,
        "DELETE",
        &format!("/channels/{stale}"),
        &root,
        None,
    )
    .await;
    assert!(status.is_success(), "{status}");

    let (status, off) = call(
        &router,
        "PATCH",
        "/space/settings",
        &root,
        Some(
            json!({"welcome_enabled": false, "welcome_channel_id": stale, "welcome_message": "hi"}),
        ),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{off}");
}
