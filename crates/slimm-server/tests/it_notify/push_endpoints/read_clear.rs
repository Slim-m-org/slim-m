// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reading a channel on one device pushes a content-free `read` to the account's other devices,
//! so a phone that is not running clears its notifications and corrects its badge.

use std::time::Duration;

use axum::Router;
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use crypto_box::SecretKey;
use serde_json::{Value, json};
use slimm_server::ids::UserId;
use slimm_server::notifications::NotificationPreference;
use slimm_server::push::PushSender;
use tower::ServiceExt;

use crate::push_endpoints::call_signals::register_device;
use crate::push_endpoints::harness::{
    MockRelay, SHORT_DEBOUNCE_MS, WAIT_TIMEOUT, app, push_config, register_user, request,
    seeded_store, spawn_mock_relay, wait_until,
};

const WINDOW: Duration = Duration::from_millis(300);

struct World {
    app: Router,
    mock: MockRelay,
    channel_id: String,
    alice_token: String,
    desktop: String,
    phone: String,
    phone_secret: SecretKey,
    store: slimm_server::store::Store,
    bob: UserId,
    _guard: crate::support::TestDbGuard,
}

async fn world() -> World {
    let (store, channel, guard) = seeded_store().await;
    let (mock, relay_url) = spawn_mock_relay().await;
    let push = PushSender::with_debounce_window_ms(&push_config(&relay_url), SHORT_DEBOUNCE_MS)
        .expect("push sender")
        .with_read_clear_window(WINDOW);
    let app = app(store.clone(), push);
    let store_kept = store.clone();
    let (alice_token, _) = register_user(&store, "alice").await;
    let (desktop, bob_id) = register_user(&store, "bob").await;
    let bob = UserId(uuid::Uuid::parse_str(&bob_id).unwrap());
    let phone = store.open_session(bob, "phone").await.unwrap().access_token;
    register_device(&app, &desktop, "android", "desktop-fcm", None).await;
    let phone_secret = register_device(&app, &phone, "android", "phone-fcm", None).await;
    World {
        app,
        mock,
        channel_id: channel.to_string(),
        alice_token,
        desktop,
        phone,
        phone_secret,
        store: store_kept,
        bob,
        _guard: guard,
    }
}

impl World {
    async fn alice_says(&self, text: &str) -> i64 {
        let response = self
            .app
            .clone()
            .oneshot(request(
                "POST",
                &format!("/channels/{}/messages", self.channel_id),
                Some(&self.alice_token),
                Some(json!({ "id": uuid::Uuid::now_v7().to_string(), "content": text })),
            ))
            .await
            .unwrap();
        crate::push_endpoints::harness::json_body(response).await["seq"]
            .as_i64()
            .expect("the sent message has a seq")
    }

    async fn read(&self, token: &str, seq: i64) {
        let response = self
            .app
            .clone()
            .oneshot(request(
                "PUT",
                &format!("/channels/{}/read", self.channel_id),
                Some(token),
                Some(json!({ "seq": seq })),
            ))
            .await
            .unwrap();
        assert_eq!(response.status(), axum::http::StatusCode::OK);
    }

    async fn wait_for_the_message_push(&self) {
        let pushed = wait_until(|| self.mock.all_messages().len() >= 2, WAIT_TIMEOUT).await;
        assert!(pushed, "the message was never pushed to both devices");
        tokio::time::sleep(WINDOW).await;
    }

    async fn phone_reports(&self, state: &str) {
        let body = json!({ "state": state });
        self.call(&self.phone, "PUT", "/push/lifecycle", Some(body))
            .await;
    }

    /// Opens the phone's own `/ws` connection on a listener over the same app.
    async fn phone_socket(&self) -> crate::support::ws::Client {
        let ctx = self.store.authenticate(&self.phone).await.unwrap().unwrap();
        let (ticket, _) = self.store.mint_ws_ticket(&ctx).await.unwrap();
        let addr = crate::support::ws::serve_router(self.app.clone()).await;
        crate::support::ws::connect(addr, &ticket).await
    }

    async fn phone_is_background(&self) -> bool {
        let targets = self.store.push_targets(&[self.bob]).await.unwrap();
        targets
            .iter()
            .any(|t| t.lifecycle_state.as_deref() == Some("background"))
    }

    async fn call(&self, token: &str, method: &str, path: &str, body: Option<Value>) {
        let response = self
            .app
            .clone()
            .oneshot(request(method, path, Some(token), body))
            .await
            .unwrap();
        assert_eq!(response.status(), axum::http::StatusCode::NO_CONTENT);
    }

    fn reads(&self) -> Vec<Value> {
        self.mock
            .all_messages()
            .into_iter()
            .filter(|m| m["kind"] == "read")
            .collect()
    }

    async fn wait_for_reads(&self, count: usize) -> Vec<Value> {
        let seen = wait_until(|| self.reads().len() >= count, WAIT_TIMEOUT).await;
        assert!(
            seen,
            "expected {count} read pushes, saw {}",
            self.reads().len()
        );
        self.reads()
    }
}

fn tokens(messages: &[Value]) -> Vec<&str> {
    messages
        .iter()
        .filter_map(|m| m["token"].as_str())
        .collect()
}

#[tokio::test]
async fn a_read_reaches_the_other_device_and_never_the_one_that_read() {
    let world = world().await;
    let seq = world.alice_says("hello").await;

    world.read(&world.desktop, seq).await;

    let reads = world.wait_for_reads(1).await;
    tokio::time::sleep(WINDOW * 2).await;
    assert_eq!(tokens(&world.reads()), vec!["phone-fcm"]);
    assert_eq!(reads.len(), 1);
}

#[tokio::test]
async fn the_read_envelope_names_the_channel_and_carries_no_content() {
    let world = world().await;
    let seq = world.alice_says("a secret").await;

    world.read(&world.desktop, seq).await;

    let read = world.wait_for_reads(1).await.remove(0);
    let sealed = BASE64.decode(read["payload"].as_str().unwrap()).unwrap();
    let envelope: Value =
        serde_json::from_slice(&world.phone_secret.unseal(&sealed).unwrap()).unwrap();
    assert_eq!(envelope["kind"], "read");
    assert_eq!(envelope["channel_id"], world.channel_id);
    let mut keys: Vec<_> = envelope.as_object().unwrap().keys().cloned().collect();
    keys.sort();
    assert_eq!(keys, ["channel_id", "domain", "kind", "sent_at", "version"]);
    assert!(!read.to_string().contains("a secret"));
}

#[tokio::test]
async fn a_burst_of_reads_in_one_channel_is_one_push() {
    let world = world().await;
    let first = world.alice_says("one").await;
    world.read(&world.desktop, first).await;
    let second = world.alice_says("two").await;
    world.read(&world.desktop, second).await;
    let third = world.alice_says("three").await;
    world.read(&world.desktop, third).await;

    world.wait_for_reads(1).await;
    tokio::time::sleep(WINDOW * 3).await;

    assert_eq!(world.reads().len(), 1);
}

#[tokio::test]
async fn a_read_that_moves_nothing_pushes_nothing() {
    let world = world().await;
    let seq = world.alice_says("hello").await;
    world.read(&world.desktop, seq).await;
    world.wait_for_reads(1).await;
    tokio::time::sleep(WINDOW * 2).await;

    world.read(&world.desktop, seq).await;
    tokio::time::sleep(WINDOW * 3).await;

    assert_eq!(world.reads().len(), 1);
}

#[tokio::test]
async fn the_phone_reading_clears_the_desktop_instead() {
    let world = world().await;
    let seq = world.alice_says("hello").await;

    world.read(&world.phone, seq).await;

    world.wait_for_reads(1).await;
    assert_eq!(tokens(&world.reads()), vec!["desktop-fcm"]);
}

#[tokio::test]
async fn marking_a_whole_channel_read_in_bulk_pushes_too() {
    let world = world().await;
    world.alice_says("hello").await;

    let response = world
        .app
        .clone()
        .oneshot(request(
            "POST",
            "/read-states/read",
            Some(&world.desktop),
            Some(json!({ "channel_ids": [world.channel_id] })),
        ))
        .await
        .unwrap();
    assert_eq!(response.status(), axum::http::StatusCode::OK);

    world.wait_for_reads(1).await;
    assert_eq!(tokens(&world.reads()), vec!["phone-fcm"]);
}

#[tokio::test]
async fn reading_a_channel_nothing_was_pushed_for_sends_no_more_reads() {
    let world = world().await;
    let first = world.alice_says("one").await;
    // Its own push would else be noted after the read, and ask for another one.
    let notified = wait_until(|| !world.mock.all_messages().is_empty(), WAIT_TIMEOUT).await;
    assert!(notified, "the message was never pushed");
    world.read(&world.desktop, first).await;
    world.wait_for_reads(1).await;
    tokio::time::sleep(WINDOW * 2).await;

    let nothing = NotificationPreference::Nothing;
    world
        .store
        .set_notification_preference(world.bob, nothing)
        .await
        .unwrap();
    let second = world.alice_says("two").await;
    world.read(&world.desktop, second).await;
    tokio::time::sleep(WINDOW * 3).await;
    assert_eq!(
        world.reads().len(),
        1,
        "no notification was ever sent for it"
    );
}

#[tokio::test]
async fn a_read_push_the_relay_refused_is_sent_again_by_the_next_read() {
    let world = world().await;
    let first = world.alice_says("one").await;
    let notified = wait_until(|| !world.mock.all_messages().is_empty(), WAIT_TIMEOUT).await;
    assert!(notified, "the message was never pushed");

    world.mock.fail_next_calls(3);
    world.read(&world.desktop, first).await;
    tokio::time::sleep(WINDOW * 4).await;
    assert!(world.reads().is_empty(), "the relay refused every attempt");

    let nothing = NotificationPreference::Nothing;
    world
        .store
        .set_notification_preference(world.bob, nothing)
        .await
        .unwrap();
    let second = world.alice_says("two").await;
    world.read(&world.desktop, second).await;
    world.wait_for_reads(1).await;
}

#[tokio::test]
async fn a_message_push_that_lands_after_a_read_push_is_still_taken_down_by_the_next_read() {
    let world = world().await;
    world.mock.answer_after(Duration::from_secs(1));
    let first = world.alice_says("one").await;
    let tried = wait_until(|| world.mock.attempt_count() >= 1, WAIT_TIMEOUT).await;
    assert!(tried, "the message push was never attempted");
    world.mock.answer_after(Duration::ZERO);

    world.read(&world.desktop, first).await;
    world.wait_for_reads(1).await;
    let landed = wait_until(
        || {
            world
                .mock
                .all_messages()
                .iter()
                .any(|m| m["kind"] != "read")
        },
        WAIT_TIMEOUT,
    )
    .await;
    assert!(landed, "the slow message push never landed");

    let nothing = NotificationPreference::Nothing;
    world
        .store
        .set_notification_preference(world.bob, nothing)
        .await
        .unwrap();
    let second = world.alice_says("two").await;
    world.read(&world.desktop, second).await;
    world.wait_for_reads(2).await;
}

#[tokio::test]
async fn a_read_clears_the_badge_a_phone_raised_while_it_was_open() {
    let world = world().await;
    let first = world.alice_says("one").await;
    world.wait_for_the_message_push().await;
    world.read(&world.desktop, first).await;
    world.wait_for_reads(1).await;
    world.call(&world.desktop, "DELETE", "/push", None).await;
    let messages = world.mock.all_messages().len();

    world.phone_reports("foreground").await;
    let second = world.alice_says("two").await;
    tokio::time::sleep(WINDOW * 2).await;
    world.phone_reports("background").await;
    assert_eq!(
        world.mock.all_messages().len(),
        messages,
        "an open phone gets no push and counts the channel itself"
    );

    world.read(&world.desktop, second).await;
    world.wait_for_reads(2).await;
}

#[tokio::test]
async fn a_read_clears_the_badge_of_a_phone_whose_socket_closed_without_a_report() {
    let world = world().await;
    let first = world.alice_says("one").await;
    world.wait_for_the_message_push().await;
    world.call(&world.desktop, "DELETE", "/push", None).await;
    let socket = world.phone_socket().await;
    world.phone_reports("foreground").await;
    world.read(&world.desktop, first).await;
    world.wait_for_reads(1).await;
    let messages = world.mock.all_messages().len();

    let second = world.alice_says("two").await;
    tokio::time::sleep(WINDOW * 2).await;
    assert_eq!(
        world.mock.all_messages().len(),
        messages,
        "an open phone gets no push and counts the channel itself"
    );
    drop(socket);
    crate::support::wait::wait_until_async("the closed phone to read as background", || {
        world.phone_is_background()
    })
    .await;

    world.read(&world.desktop, second).await;
    world.wait_for_reads(2).await;
}
