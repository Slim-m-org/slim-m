// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `in_call` on `GET /dms`: an app that starts during a call learns of it from the list itself.

use axum::Router;
use serde_json::{Value, json};
use slimm_server::permissions::Permissions;
use slimm_server::voice::VoiceService;
use tower::ServiceExt;

use crate::support;
use support::app::{json_body, register_token_id as register, request};

struct World {
    app: Router,
    alice: String,
    bob: String,
    channel: String,
    _guard: support::TestDbGuard,
}

async fn world() -> World {
    let (store, guard) = support::new_store("slimm-dm-in-call-test").await;
    let everyone = Permissions::VIEW_CHANNEL.union(Permissions::CONNECT);
    store.create_role("everyone", everyone, true).await.unwrap();
    let voice = VoiceService::for_test(
        "wss://livekit.example.com",
        "APItestkey",
        "a-test-secret-of-at-least-32-characters",
    );
    let app = support::app::builder(store.clone()).voice(voice).router();
    let (alice, _) = register(&store, "alice").await;
    let (bob, bob_id) = register(&store, "bob").await;
    let mut world = World {
        app,
        alice,
        bob,
        channel: String::new(),
        _guard: guard,
    };
    let dm = call(
        &world,
        "POST",
        &format!("/dms/{bob_id}"),
        &world.alice,
        None,
    )
    .await;
    world.channel = dm["channel_id"].as_str().unwrap().to_owned();
    world
}

async fn call(world: &World, method: &str, uri: &str, token: &str, body: Option<Value>) -> Value {
    let response = world
        .app
        .clone()
        .oneshot(request(method, uri, Some(token), body))
        .await
        .unwrap();
    assert!(
        response.status().is_success(),
        "{uri}: {}",
        response.status()
    );
    if response.status() == axum::http::StatusCode::NO_CONTENT {
        return Value::Null;
    }
    json_body(response).await
}

async fn heartbeat(world: &World, method: &str, token: &str) {
    let uri = format!("/channels/{}/voice/heartbeat", world.channel);
    call(world, method, &uri, token, None).await;
}

async fn listed(world: &World, token: &str) -> Value {
    call(world, "GET", "/dms", token, None).await[0].clone()
}

#[tokio::test]
async fn the_list_flags_a_call_somebody_else_is_in() {
    let world = world().await;
    assert!(listed(&world, &world.alice).await.get("in_call").is_none());

    heartbeat(&world, "POST", &world.bob).await;

    assert_eq!(listed(&world, &world.alice).await["in_call"], true);
    assert!(
        listed(&world, &world.bob).await.get("in_call").is_none(),
        "being alone in the call yourself is not somebody calling"
    );
}

#[tokio::test]
async fn somebody_who_appears_offline_is_left_out() {
    let world = world().await;
    let hidden = json!({ "visibility": "hidden" });
    call(&world, "PATCH", "/presence", &world.bob, Some(hidden)).await;

    heartbeat(&world, "POST", &world.bob).await;

    assert!(listed(&world, &world.alice).await.get("in_call").is_none());
}

#[tokio::test]
async fn a_finished_call_is_no_longer_flagged() {
    let world = world().await;
    heartbeat(&world, "POST", &world.bob).await;

    heartbeat(&world, "DELETE", &world.bob).await;

    assert!(listed(&world, &world.alice).await.get("in_call").is_none());
}
