// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `relay::send` against a stub that enforces the relay's per-request message cap.

use std::sync::{Arc, Mutex};

use axum::extract::State;
use axum::http::StatusCode;
use axum::routing::post;
use axum::{Json, Router};
use serde_json::{Value, json};
use tokio::net::TcpListener;

use super::*;
use crate::ids::{DeviceId, UserId};
use crate::push::sealing::TokenSlot;

const RELAY_MAX_MESSAGES: usize = 500;

#[derive(Clone)]
struct Stub {
    batch_sizes: Arc<Mutex<Vec<usize>>>,
    fail_token: Option<&'static str>,
}

async fn handle(State(stub): State<Stub>, Json(body): Json<Value>) -> (StatusCode, Json<Value>) {
    let messages = body["messages"].as_array().unwrap();
    stub.batch_sizes.lock().unwrap().push(messages.len());
    let rejected = messages.len() > RELAY_MAX_MESSAGES
        || messages
            .iter()
            .any(|m| Some(m["token"].as_str().unwrap()) == stub.fail_token);
    if rejected {
        return (StatusCode::BAD_REQUEST, Json(json!({"error": "rejected"})));
    }
    let results: Vec<Value> = messages
        .iter()
        .map(|m| json!({"token": m["token"], "status": "delivered"}))
        .collect();
    (StatusCode::OK, Json(json!({ "results": results })))
}

async fn spawn_stub(fail_token: Option<&'static str>) -> (String, Stub) {
    let stub = Stub {
        batch_sizes: Arc::default(),
        fail_token,
    };
    let app = Router::new()
        .route("/v1/send", post(handle))
        .with_state(stub.clone());
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}/v1/send", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    (url, stub)
}

fn sealed(count: usize) -> Vec<SealedMessage> {
    (0..count)
        .map(|i| SealedMessage {
            user_id: UserId::generate(),
            device_id: DeviceId::generate(),
            platform: "android".to_owned(),
            token: format!("token-{i}"),
            slot: TokenSlot::Push,
            kind: "message",
            payload: "sealed".to_owned(),
            ring_id: None,
            send_id: None,
        })
        .collect()
}

#[tokio::test]
async fn a_batch_over_the_relay_cap_is_split_and_every_device_is_answered() {
    let (url, stub) = spawn_stub(None).await;
    let messages = sealed(RELAY_MAX_MESSAGES + 1);
    let answer = send(&reqwest::Client::new(), &url, "key", &messages)
        .await
        .expect("a 501-device batch must not be refused as a whole");
    assert_eq!(answer.results.len(), messages.len());
    assert!(
        stub.batch_sizes
            .lock()
            .unwrap()
            .iter()
            .all(|n| *n <= MAX_BATCH)
    );
}

#[tokio::test]
async fn a_rejected_chunk_only_loses_its_own_devices() {
    let (url, _stub) = spawn_stub(Some("token-0")).await;
    let messages = sealed(MAX_BATCH * 2);
    let answer = send(&reqwest::Client::new(), &url, "key", &messages)
        .await
        .expect("one good chunk is enough for a partial answer");
    assert_eq!(answer.results.len(), MAX_BATCH);
    assert!(answer.results.iter().all(|r| r.token != "token-0"));
}

#[tokio::test]
async fn every_chunk_failing_is_an_error() {
    let (url, _stub) = spawn_stub(Some("token-0")).await;
    let messages = sealed(MAX_BATCH);
    assert!(
        send(&reqwest::Client::new(), &url, "key", &messages)
            .await
            .is_err()
    );
}

async fn spawn_fixed(body: Value) -> String {
    let app = Router::new().route(
        "/v1/send",
        post(move || {
            let body = body.clone();
            async move { Json(body) }
        }),
    );
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}/v1/send", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    url
}

#[tokio::test]
async fn an_oversized_answer_is_refused_without_being_read_whole() {
    let padding = "x".repeat(MAX_RESPONSE_BYTES * 2);
    let url = spawn_fixed(json!({ "results": [], "padding": padding })).await;
    let outcome = send(&reqwest::Client::new(), &url, "key", &sealed(1)).await;
    assert!(matches!(outcome, Err(ref err) if !err.retryable));
}

#[tokio::test]
async fn results_past_the_number_sent_are_dropped() {
    let results: Vec<Value> = (0..50)
        .map(|i| json!({ "token": format!("token-{i}"), "status": "delivered" }))
        .collect();
    let url = spawn_fixed(json!({ "results": results })).await;
    let answered = send(&reqwest::Client::new(), &url, "key", &sealed(2))
        .await
        .unwrap();
    assert_eq!(answered.results.len(), 2);
}

/// The relay may have done its work, and each further chunk would hold up the rest as long again.
#[tokio::test]
async fn after_a_timeout_the_rest_is_not_sent() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}/v1/send", listener.local_addr().unwrap());
    let (calls, seen) = tokio::sync::mpsc::unbounded_channel();
    let hang = move || {
        calls.send(()).unwrap();
        std::future::pending::<StatusCode>()
    };
    let app = Router::new().route("/v1/send", post(hang));
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    let impatient = reqwest::Client::builder().timeout(std::time::Duration::from_millis(300));
    let messages = sealed(MAX_BATCH * 3);
    let answer = send(&impatient.build().unwrap(), &url, "key", &messages).await;
    let failure = answer.err().expect("nothing was answered");
    assert!(failure.timed_out && !failure.retryable, "{failure}");
    assert_eq!((seen.len(), failure.not_sent), (1, MAX_BATCH * 2));
}

#[tokio::test]
async fn nobody_listening_is_no_timeout() {
    let closed = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}/v1/send", closed.local_addr().unwrap());
    drop(closed);
    let answer = send(&reqwest::Client::new(), &url, "key", &sealed(1)).await;
    let failure = answer.err().expect("nobody listens");
    assert!(!failure.timed_out && failure.retryable, "{failure}");
}
