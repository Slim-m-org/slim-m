// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A canvas cursor held over HTTP: it reaches a socket client as the cursor frame a socket relays, lapses with its ttl,
//! and ends with its session, its member or its access to the board.

use std::sync::Arc;
use std::time::Duration;

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::hub::{Event, Hub};
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::ratelimit::Class;
use tower::ServiceExt;

use crate::support;
use support::app::request_authed as request;
use support::ws::{Client, connect, serve, user_ticket, wait_for_frame};

const MOVED: &str = "canvas.cursor.moved";
const SEEN: Duration = Duration::from_secs(5);

struct World {
    state: slimm_server::http::AppState,
    channel: ChannelId,
    admin_token: String,
    watcher: Client,
    bob: (String, UserId),
    _guard: support::TestDbGuard,
}

async fn world() -> World {
    let (store, guard) = support::new_store("slimm-canvas-cursor-http").await;
    let (admin_token, admin_ticket, admin_id) = user_ticket(&store, "alice").await;
    store.bootstrap_deployment(admin_id).await.unwrap();
    let channel = store.create_channel("board", "canvas").await.unwrap().id;
    let (bob_token, _, bob_id) = user_ticket(&store, "bob").await;
    let state = support::app::builder(store).hub(Hub::new()).build();
    let addr = serve(state.clone()).await;
    World {
        watcher: connect(addr, &admin_ticket).await,
        state,
        channel,
        admin_token,
        bob: (bob_token, bob_id),
        _guard: guard,
    }
}

impl World {
    fn uri(&self) -> String {
        format!("/channels/{}/canvas/cursor", self.channel)
    }

    async fn call(&self, method: &str, token: &str, body: Option<Value>) -> (StatusCode, Value) {
        let response = slimm_server::http::router(self.state.clone())
            .oneshot(request(method, &self.uri(), token, body))
            .await
            .unwrap();
        let status = response.status();
        (status, support::app::json_body_or_null(response).await)
    }

    async fn put(&self, body: Value) -> (StatusCode, Value) {
        self.call("PUT", &self.bob.0, Some(body)).await
    }

    /// The next cursor frame from bob, whatever it says.
    async fn frame(&mut self) -> Value {
        wait_for_frame(&mut self.watcher, MOVED, SEEN)
            .await
            .expect("no cursor frame arrived")
    }

    async fn left(&mut self) -> bool {
        wait_for_frame(&mut self.watcher, MOVED, SEEN)
            .await
            .is_some_and(|f| f["left"] == true)
    }

    fn viewing(&self) -> bool {
        self.state
            .hub
            .canvas_viewers()
            .entries(self.channel)
            .iter()
            .any(|(user, _)| *user == self.bob.1)
    }
}

#[tokio::test]
async fn a_put_reaches_a_socket_client_as_a_cursor_frame() {
    let mut w = world().await;
    let (status, body) = w
        .put(json!({ "x": 12.5, "y": -4.0, "ttl_seconds": 30 }))
        .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["ttl_seconds"], 30);

    let frame = w.frame().await;
    assert_eq!(frame["user_id"], w.bob.1.to_string());
    assert_eq!(frame["channel_id"], w.channel.to_string());
    assert_eq!(
        (frame["x"].as_f64(), frame["y"].as_f64()),
        (Some(12.5), Some(-4.0))
    );
    assert_ne!(frame["left"], true);
}

#[tokio::test]
async fn the_cursor_lapses_with_its_ttl_and_the_holder_stops_viewing() {
    let mut w = world().await;
    w.put(json!({ "x": 1.0, "y": 1.0, "ttl_seconds": 1 })).await;
    assert!(w.viewing(), "a live cursor counts as viewing the board");
    assert_ne!(w.frame().await["left"], true);
    assert!(w.left().await, "the lapse is announced as a leave");
    assert!(!w.viewing());
}

#[tokio::test]
async fn a_delete_clears_the_cursor_and_is_idempotent() {
    let mut w = world().await;
    w.put(json!({ "x": 1.0, "y": 1.0 })).await;
    w.frame().await;
    let (status, _) = w.call("DELETE", &w.bob.0.clone(), None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert!(w.left().await);
    assert!(!w.viewing());
    let (status, _) = w.call("DELETE", &w.bob.0.clone(), None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
}

#[tokio::test]
async fn signing_out_clears_the_cursor() {
    let mut w = world().await;
    w.put(json!({ "x": 1.0, "y": 1.0 })).await;
    w.frame().await;
    let response = slimm_server::http::router(w.state.clone())
        .oneshot(request("POST", "/auth/logout", &w.bob.0, None))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::NO_CONTENT);
    assert!(w.left().await);
}

#[tokio::test]
async fn removing_the_member_clears_the_cursor() {
    let mut w = world().await;
    w.put(json!({ "x": 1.0, "y": 1.0 })).await;
    w.frame().await;
    let uri = format!("/members/{}/removal", w.bob.1);
    let response = slimm_server::http::router(w.state.clone())
        .oneshot(request("PUT", &uri, &w.admin_token, Some(json!({}))))
        .await
        .unwrap();
    assert!(response.status().is_success());
    assert!(w.left().await);
    assert!(!w.viewing());
}

#[tokio::test]
async fn losing_the_board_clears_the_cursor() {
    let mut w = world().await;
    w.put(json!({ "x": 1.0, "y": 1.0 })).await;
    w.frame().await;
    w.state
        .store
        .set_member_overwrite(
            w.channel,
            w.bob.1,
            Permissions::NONE,
            Permissions::VIEW_CHANNEL,
        )
        .await
        .unwrap();
    w.state.hub.publish(Event::OverwriteChanged {
        channel_id: w.channel,
        previously_visible_to: Arc::new(vec![w.bob.1]),
    });
    assert!(w.left().await);
}

#[tokio::test]
async fn a_position_off_the_board_or_a_bad_ttl_is_a_400() {
    let w = world().await;
    for body in [
        json!({ "x": 2881.0, "y": 0.0 }),
        json!({ "x": 0.0, "y": -541.0 }),
        json!({ "x": 0.0, "y": 0.0, "ttl_seconds": 0 }),
        json!({ "x": 0.0, "y": 0.0, "ttl_seconds": 61 }),
    ] {
        let (status, _) = w.put(body.clone()).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    }
    let (status, _) = w.put(json!({ "x": 2880.0, "y": 1620.0 })).await;
    assert_eq!(
        status,
        StatusCode::OK,
        "the board's own corner is inside it"
    );
}

#[tokio::test]
async fn a_member_who_cannot_see_the_channel_is_refused() {
    let w = world().await;
    w.state
        .store
        .set_member_overwrite(
            w.channel,
            w.bob.1,
            Permissions::NONE,
            Permissions::VIEW_CHANNEL,
        )
        .await
        .unwrap();
    let (status, _) = w.put(json!({ "x": 0.0, "y": 0.0 })).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert!(!w.viewing());
}

#[tokio::test]
async fn a_cursor_is_held_on_a_few_boards_per_user() {
    let w = world().await;
    let mut statuses = Vec::new();
    for n in 0..5 {
        let channel = w
            .state
            .store
            .create_channel(&format!("board{n}"), "canvas")
            .await
            .unwrap()
            .id;
        let uri = format!("/channels/{channel}/canvas/cursor");
        let response = slimm_server::http::router(w.state.clone())
            .oneshot(request(
                "PUT",
                &uri,
                &w.bob.0,
                Some(json!({ "x": 0.0, "y": 0.0 })),
            ))
            .await
            .unwrap();
        statuses.push(response.status());
    }
    assert_eq!(statuses[3], StatusCode::OK);
    assert_eq!(statuses[4], StatusCode::CONFLICT);
}

/// Spends the budget through the limiter itself: a flood over HTTP races the
/// refill, and on a slow runner 200 requests took long enough to never run out.
#[tokio::test]
async fn a_put_over_the_canvas_budget_is_rate_limited() {
    let w = world().await;
    let (status, _) = w.put(json!({ "x": 0.0, "y": 0.0 })).await;
    assert_eq!(status, StatusCode::OK, "the first put is within budget");
    let key = format!("u:{}", w.bob.1);
    while w.state.limiter.check(Class::Canvas, &key) {}
    let (status, _) = w.put(json!({ "x": 0.0, "y": 0.0 })).await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS);
}
