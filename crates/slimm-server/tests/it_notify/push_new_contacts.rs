// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! First messages from many new people reach a phone as three pushes and one summary.

use std::sync::Arc;
use std::time::Duration;

use axum::extract::State;
use axum::routing::post;
use axum::{Json, Router};
use crypto_box::SecretKey;
use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::db;
use slimm_server::ids::UserId;
use slimm_server::permissions::Permissions;
use slimm_server::push::PushSender;
use slimm_server::store::Store;
use tokio::net::TcpListener;
use tokio::sync::Mutex;
use tower::ServiceExt;

use crate::push_envelope_harness::{account, register_push, request, unseal};

const WINDOW: Duration = Duration::from_millis(1500);

struct World {
    app: Router,
    store: Store,
    push: PushSender,
    sent: Arc<Mutex<Vec<Value>>>,
    reader: Person,
    phone: SecretKey,
    _guard: crate::support::TestDbGuard,
}

struct Person {
    id: UserId,
    token: String,
}

async fn capturing_relay() -> (Arc<Mutex<Vec<Value>>>, String) {
    let sent = Arc::new(Mutex::new(Vec::new()));
    let router = Router::new()
        .route(
            "/v1/send",
            post(
                |State(sent): State<Arc<Mutex<Vec<Value>>>>, Json(body): Json<Value>| async move {
                    let messages = body["messages"].as_array().cloned().unwrap_or_default();
                    let results: Vec<Value> = messages
                        .iter()
                        .map(|m| json!({ "token": m["token"], "status": "delivered" }))
                        .collect();
                    sent.lock().await.extend(messages);
                    Json(json!({ "results": results }))
                },
            ),
        )
        .with_state(sent.clone());
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
    (sent, format!("http://{addr}"))
}

async fn person(store: &Store, name: &str) -> Person {
    let token = account(store, name, &format!("Display {name}")).await;
    let id = store.live_user_id_by_username(name).await.unwrap().unwrap();
    Person { id, token }
}

async fn world(window: Duration) -> World {
    let (path, guard) = crate::support::TestDbGuard::new("slimm-push-new-contacts-test");
    let config = Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..Config::default()
    };
    let store = Store::new(db::connect(&config).await.expect("connect + migrate"));
    let everyone = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    store.create_role("everyone", everyone, true).await.unwrap();
    let (sent, relay_url) = capturing_relay().await;
    let config = Config {
        push_relay_url: Some(relay_url),
        push_relay_key: Some("test-relay-key".to_owned()),
        ..config
    };
    let push = PushSender::with_debounce_window_ms(&config, 50)
        .expect("push sender")
        .with_new_contact_window(window);
    let app = crate::support::app::builder(store.clone())
        .push(push.clone())
        .router();
    let reader = person(&store, "reader").await;
    let phone = register_push(&app, &reader.token, "phone", false).await;
    World {
        app,
        store,
        push,
        sent,
        reader,
        phone,
        _guard: guard,
    }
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
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .unwrap();
    serde_json::from_slice(&bytes).unwrap_or(Value::Null)
}

/// Opens `from`'s conversation with `to` and says `content` there; answers the channel.
async fn write(world: &World, from: &Person, to: UserId, content: &str) -> String {
    let dm = call(world, "POST", &format!("/dms/{to}"), &from.token, None).await;
    let channel = dm["channel_id"].as_str().unwrap().to_owned();
    say(world, from, &channel, content).await;
    channel
}

async fn say(world: &World, from: &Person, channel: &str, content: &str) {
    let body = json!({ "id": uuid::Uuid::now_v7().to_string(), "content": content });
    let uri = format!("/channels/{channel}/messages");
    call(world, "POST", &uri, &from.token, Some(body)).await;
}

async fn strangers(world: &World, range: std::ops::Range<usize>) -> Vec<(Person, String)> {
    let mut out = Vec::new();
    for i in range {
        let stranger = person(&world.store, &format!("stranger{i}")).await;
        let channel = write(world, &stranger, world.reader.id, "hello there").await;
        out.push((stranger, channel));
        // One at a time, so which three are first is not a race.
        settle(world).await;
    }
    out
}

/// Waits until no push has arrived for a moment.
async fn settle(world: &World) {
    let mut count = usize::MAX;
    loop {
        let now = world.sent.lock().await.len();
        if now == count {
            return;
        }
        count = now;
        tokio::time::sleep(Duration::from_millis(60)).await;
    }
}

async fn envelopes(world: &World, token: &str, key: &SecretKey) -> Vec<Value> {
    let sent = world.sent.lock().await;
    sent.iter()
        .filter(|m| m["token"] == token && m["kind"] != "read")
        .map(|m| unseal(m, key))
        .collect()
}

async fn after_window(world: &World) {
    tokio::time::sleep(WINDOW + Duration::from_millis(300)).await;
    settle(world).await;
}

fn summaries(envelopes: &[Value]) -> Vec<&Value> {
    envelopes
        .iter()
        .filter(|e| !e["summary"].is_null())
        .collect()
}

#[tokio::test]
async fn ten_strangers_are_three_pushes_and_one_summary_that_names_nobody() {
    let world = world(WINDOW).await;
    let people = strangers(&world, 0..10).await;
    say(&world, &people[5].0, &people[5].1, "again").await;
    after_window(&world).await;

    let got = envelopes(&world, "phone", &world.phone).await;
    assert_eq!(got.len(), 4, "{got:#?}");
    let summary = summaries(&got);
    assert_eq!(summary.len(), 1);
    assert_eq!(summary[0]["summary"], 7);
    assert_eq!(summary[0]["channel_id"], "all-messages");
    assert_eq!(summary[0]["sender"], "New messages");
    assert_eq!(summary[0]["body"], "7 new conversations");
    let text = summary[0].to_string();
    assert!(
        !text.contains("stranger") && !text.contains("hello"),
        "{text}"
    );
}

#[tokio::test]
async fn somebody_talked_to_or_read_and_a_mention_are_never_bundled() {
    let world = world(WINDOW).await;
    let friend = person(&world.store, "friend").await;
    let known = person(&world.store, "known").await;
    let answered = write(&world, &friend, world.reader.id, "hi").await;
    say(&world, &world.reader, &answered, "hi back").await;
    let read = write(&world, &known, world.reader.id, "hi").await;
    let marker = json!({ "seq": 1 });
    let uri = format!("/channels/{read}/read");
    call(&world, "PUT", &uri, &world.reader.token, Some(marker)).await;
    settle(&world).await;
    tokio::time::sleep(WINDOW).await;
    world.sent.lock().await.clear();

    let people = strangers(&world, 0..4).await;
    say(&world, &friend, &answered, "one").await;
    settle(&world).await;
    say(&world, &known, &read, "two").await;
    settle(&world).await;
    say(&world, &people[3].0, &people[3].1, "hey @reader").await;
    settle(&world).await;

    let got = envelopes(&world, "phone", &world.phone).await;
    assert_eq!(
        got.len(),
        6,
        "three strangers, two known, one mention: {got:#?}"
    );
    assert!(summaries(&got).is_empty());
}

#[tokio::test]
async fn what_was_read_or_blocked_meanwhile_leaves_the_count() {
    let world = world(WINDOW).await;
    let people = strangers(&world, 0..6).await;
    let uri = format!("/channels/{}/read", people[3].1);
    call(
        &world,
        "PUT",
        &uri,
        &world.reader.token,
        Some(json!({ "seq": 1 })),
    )
    .await;
    let blocked = people[4].0.id;
    world
        .store
        .block_user(world.reader.id, blocked)
        .await
        .unwrap();
    after_window(&world).await;

    let got = envelopes(&world, "phone", &world.phone).await;
    let summary = summaries(&got);
    assert_eq!(summary.len(), 1, "{got:#?}");
    assert_eq!(summary[0]["body"], "1 new conversation");
}

#[tokio::test]
async fn each_device_of_a_person_gets_its_own_summary() {
    let world = world(WINDOW).await;
    let second = world
        .store
        .open_session(world.reader.id, "tablet")
        .await
        .unwrap()
        .access_token;
    let tablet = register_push(&world.app, &second, "tablet", true).await;
    strangers(&world, 0..5).await;
    after_window(&world).await;

    for (token, key) in [("phone", &world.phone), ("tablet", &tablet)] {
        let got = envelopes(&world, token, key).await;
        assert_eq!(got.len(), 4, "{token}: {got:#?}");
        assert_eq!(summaries(&got)[0]["summary"], 2, "{token}");
    }
}

#[tokio::test]
async fn a_server_that_stops_sends_the_summary_it_still_holds() {
    let world = world(Duration::from_secs(600)).await;
    strangers(&world, 0..5).await;
    assert_eq!(envelopes(&world, "phone", &world.phone).await.len(), 3);

    world.push.finish_up().await;

    let got = envelopes(&world, "phone", &world.phone).await;
    assert_eq!(got.len(), 4, "{got:#?}");
    assert_eq!(summaries(&got)[0]["summary"], 2);
}
