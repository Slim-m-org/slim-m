// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A push the relay has not taken is neither cut off by a sleep nor left to the next visit.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

use axum::extract::State;
use axum::http::StatusCode;
use axum::routing::post;
use axum::{Json, Router};
use base64::Engine as _;
use serde_json::{Value, json};
use slimm_server::ids::MessageId;
use tokio::sync::Semaphore;

use super::rig::{self, Server, Space, now_ms};

/// Holds every request until it is let go and then fails it, until it is mended.
#[derive(Clone)]
struct Relay {
    is_mended: Arc<AtomicBool>,
    let_go: Arc<Semaphore>,
    asked: Arc<AtomicUsize>,
    delivered: Arc<AtomicUsize>,
}

async fn send(
    State(relay): State<Relay>,
    Json(body): Json<Value>,
) -> Result<Json<Value>, StatusCode> {
    relay.asked.fetch_add(1, Ordering::SeqCst);
    if !relay.is_mended.load(Ordering::SeqCst) {
        relay.let_go.acquire().await.unwrap().forget();
        return Err(StatusCode::INTERNAL_SERVER_ERROR);
    }
    let messages = body["messages"].as_array().cloned().unwrap_or_default();
    relay.delivered.fetch_add(messages.len(), Ordering::SeqCst);
    let results: Vec<_> = messages
        .iter()
        .map(|m| json!({ "token": m["token"], "status": "delivered" }))
        .collect();
    Ok(Json(json!({ "results": results })))
}

async fn relay() -> (String, Relay) {
    let relay = Relay {
        is_mended: Arc::default(),
        let_go: Arc::new(Semaphore::new(0)),
        asked: Arc::default(),
        delivered: Arc::default(),
    };
    let app = Router::new()
        .route("/v1/send", post(send))
        .with_state(relay.clone());
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    (url, relay)
}

fn ask_in_a_hurry(server: &mut Server) -> Value {
    server.ask_with(&json!({"ask": "sleep", "quiet_ms": 0}))
}

fn refused_for(verdict: &Value, why: &str) -> bool {
    verdict["sleep"] == false && verdict["because"].as_array().unwrap().contains(&json!(why))
}

#[tokio::test(flavor = "multi_thread")]
async fn a_push_is_never_lost_to_a_sleep() {
    let space = Space::new("slimm-sleep-push").await;
    let (_, bob) = space.add_person("bob").await;
    let ann = space.session_of("root").await;
    let general = space.general().await;
    let (url, relay) = relay().await;
    let settings = [
        ("SLIMM_PUSH_RELAY_URL", url.as_str()),
        ("SLIMM_PUSH_RELAY_KEY", "key"),
    ];
    let mut server = space.start_with(&settings);
    let key = base64::engine::general_purpose::STANDARD.encode([7u8; 32]);
    let phone = json!({"platform": "ios", "push_token": "bobs", "push_public_key": key});
    let (status, _) = rig::call(&space, "PUT", "/push", &bob, Some(phone)).await;
    assert_eq!(status, 204);
    let message = json!({"id": MessageId::generate().to_string(), "content": "Tea?"});
    let path = format!("/channels/{general}/messages");
    let (status, answer) = rig::call(&space, "POST", &path, &ann, Some(message)).await;
    assert!(status < 300, "{status} {answer}");
    rig::wait_until("the relay is asked", || {
        relay.asked.load(Ordering::SeqCst) == 1
    });

    let verdict = ask_in_a_hurry(&mut server);
    assert!(refused_for(&verdict, "pushes"), "{verdict}");
    relay.let_go.add_permits(1);

    let mut verdict = Value::Null;
    rig::wait_until("it sleeps after the failed try", || {
        verdict = ask_in_a_hurry(&mut server);
        verdict["sleep"] == true
    });
    server.ended();
    let next_try = space.number("SELECT next_try_at FROM push_outbox").await;
    assert!(next_try > now_ms(), "the push waits for its next try");
    assert_eq!(verdict["next_due_at"], next_try, "and the sleep names it");

    relay.is_mended.store(true, Ordering::SeqCst);
    space.make_pushes_due().await;
    let mut server = space.start_with(&settings);
    let verdict = ask_in_a_hurry(&mut server);
    assert!(refused_for(&verdict, "due"), "{verdict}");
    rig::wait_until("it sleeps after the push", || {
        ask_in_a_hurry(&mut server)["sleep"] == true
    });
    server.ended();
    assert_eq!(relay.delivered.load(Ordering::SeqCst), 1);
    assert_eq!(space.number("SELECT COUNT(*) FROM push_outbox").await, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_sleep_ends_for_the_notice_that_somebody_waits() {
    let space = Space::new("slimm-sleep-notice").await;
    let since = now_ms() + 60 * 60 * 1000;
    space.keep_waiting("bob", since).await;
    let (url, _relay) = relay().await;
    let settings = [
        ("SLIMM_PUSH_RELAY_URL", url.as_str()),
        ("SLIMM_PUSH_RELAY_KEY", "key"),
    ];
    let mut server = space.start_with(&settings);
    let mut verdict = Value::Null;
    rig::wait_until("it sleeps", || {
        verdict = ask_in_a_hurry(&mut server);
        verdict["sleep"] == true
    });
    server.ended();
    assert_eq!(verdict["next_due_at"], since + 30 * 1000);
}
