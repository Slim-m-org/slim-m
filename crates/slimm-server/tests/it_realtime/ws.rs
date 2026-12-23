// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! End-to-end WebSocket tests against a real server on an ephemeral port, driven
//! by a real WebSocket client. Covers the two-client fan-out and ordering and
//! the per-event permission filter, including a store error while resolving
//! it, and the durable/ephemeral channel split's lag behavior. Session-lifecycle
//! closes (logout, device removal, account deletion, a bad ticket) live in
//! `tests/it_realtime/ws_session_lifecycle.rs`.

use std::sync::Arc;
use std::time::Duration;

use axum::body::Body;
use axum::http::{Request, StatusCode};
use futures_util::StreamExt;
use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::db;
use slimm_server::http::{self};
use slimm_server::hub::{CanvasEvent, Event, MessageEvent};
use slimm_server::ids::MessageId;
use slimm_server::permissions::Permissions;
use slimm_server::store::{NewMessage, Store};
use sqlx::SqlitePool;
use tokio_tungstenite::tungstenite::Message as WsMessage;
use tower::ServiceExt;
use uuid::Uuid;

use crate::support;
use support::ws::{Client, connect, read_frame_within, serve, user_ticket};

/// Like [`new_store`], but also hands back the raw pool so a test can break a
/// single query for real; see
/// `a_store_error_authorizing_fan_out_closes_the_connection`.
async fn new_store_with_pool() -> (Store, SqlitePool, support::TestDbGuard) {
    let (path, guard) = support::TestDbGuard::new("slimm-ws-test");
    let config = Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..Config::default()
    };
    let pool = db::connect(&config).await.expect("connect + migrate");
    (Store::new(pool.clone()), pool, guard)
}

/// Reads the next text frame as JSON, skipping any control frames.
///
/// Also skips `presence.changed`, which every connect and disconnect publishes
/// on the shared hub (`presence.rs` covers it), and `read_state.changed`,
/// which a send publishes for its author (`read_state_devices.rs` covers it).
async fn read_frame(ws: &mut Client) -> Value {
    tokio::time::timeout(support::ws::FRAME_TIMEOUT, async {
        loop {
            match ws.next().await {
                Some(Ok(WsMessage::Text(text))) => {
                    let frame: Value = serde_json::from_str(text.as_str()).unwrap();
                    let kind = frame["type"].as_str().unwrap_or_default();
                    if kind == "presence.changed" || kind == "read_state.changed" {
                        continue;
                    }
                    return frame;
                }
                Some(Ok(_)) => continue,
                other => panic!("expected a text frame, got {other:?}"),
            }
        }
    })
    .await
    .expect("no frame arrived in time")
}

/// Resolves once the socket has closed (a close frame, end of stream, or error).
async fn wait_closed(ws: &mut Client) {
    loop {
        match ws.next().await {
            None | Some(Ok(WsMessage::Close(_))) | Some(Err(_)) => return,
            Some(Ok(_)) => continue,
        }
    }
}

fn send_request(uri: &str, token: &str, body: Value) -> Request<Body> {
    Request::builder()
        .method("POST")
        .uri(uri)
        .header("authorization", format!("Bearer {token}"))
        .header("content-type", "application/json")
        .body(Body::from(body.to_string()))
        .unwrap()
}

#[tokio::test]
async fn two_clients_receive_fan_out_in_order() {
    let (store, _guard) = support::new_store("slimm-ws-test").await;
    store
        .create_role(
            "everyone",
            Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES),
            true,
        )
        .await
        .unwrap();
    let channel = store.create_channel("general", "text").await.unwrap();
    let state = support::app::state(store.clone());

    let (alice_access, alice_ticket, _alice) = user_ticket(&store, "alice").await;
    let (_bob_access, bob_ticket, _bob) = user_ticket(&store, "bob").await;

    let addr = serve(state.clone()).await;
    let mut alice_ws = connect(addr, &alice_ticket).await;
    let mut bob_ws = connect(addr, &bob_ticket).await;

    // A REST send on a router sharing the same hub reaches both connections.
    let uri = format!("/channels/{}/messages", channel.id);
    let response = http::router(state.clone())
        .oneshot(send_request(
            &uri,
            &alice_access,
            json!({ "id": Uuid::now_v7().to_string(), "content": "hello everyone" }),
        ))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);

    for ws in [&mut alice_ws, &mut bob_ws] {
        let frame = read_frame(ws).await;
        assert_eq!(frame["type"], "message.created");
        assert_eq!(frame["seq"], 1);
        assert_eq!(frame["message"]["content"], "hello everyone");
    }
}

#[tokio::test]
async fn fan_out_respects_view_permission() {
    let (store, _guard) = support::new_store("slimm-ws-test").await;
    store
        .create_role(
            "everyone",
            Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES),
            true,
        )
        .await
        .unwrap();
    let channel = store.create_channel("general", "text").await.unwrap();
    let state = support::app::state(store.clone());

    let (alice_access, alice_ticket, _alice) = user_ticket(&store, "alice").await;
    let (_bob_access, bob_ticket, bob) = user_ticket(&store, "bob").await;

    // Deny bob the view of this channel specifically.
    store
        .set_member_overwrite(
            channel.id,
            bob,
            Permissions::NONE,
            Permissions::VIEW_CHANNEL,
        )
        .await
        .unwrap();

    let addr = serve(state.clone()).await;
    let mut alice_ws = connect(addr, &alice_ticket).await;
    let mut bob_ws = connect(addr, &bob_ticket).await;

    let uri = format!("/channels/{}/messages", channel.id);
    http::router(state.clone())
        .oneshot(send_request(
            &uri,
            &alice_access,
            json!({ "id": Uuid::now_v7().to_string(), "content": "members only" }),
        ))
        .await
        .unwrap();

    // Alice, who can view, receives it.
    let frame = read_frame(&mut alice_ws).await;
    assert_eq!(frame["type"], "message.created");

    // Bob, denied view of this channel, receives nothing within a short window.
    let bob_next = tokio::time::timeout(Duration::from_millis(300), read_frame(&mut bob_ws)).await;
    assert!(bob_next.is_err(), "bob must not receive a hidden channel");
}

/// A store error while resolving the fan-out permission check must not read
/// as "not visible" and be silently dropped: `/sync` filters purely by seq,
/// so a connection whose cursor has already moved past a dropped event can
/// never recover it short of a full channel reset. The connection closes
/// instead, onto the same resync path a lagged subscriber already takes.
///
/// The message is sent through `Store::send_message` directly rather than the
/// REST handler, and the column is broken before that call rather than after:
/// the REST handler's own permission check reads the identical query, so
/// breaking it first (rather than racing the handler's send against the
/// asynchronous fan-out) is what makes this deterministic instead of racy.
#[tokio::test]
async fn a_store_error_authorizing_fan_out_closes_the_connection() {
    let (store, pool, _guard) = new_store_with_pool().await;
    store
        .create_role(
            "everyone",
            Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES),
            true,
        )
        .await
        .unwrap();
    let channel = store.create_channel("general", "text").await.unwrap();
    let state = support::app::state(store.clone());

    let (_alice_access, _alice_ticket, alice) = user_ticket(&store, "alice").await;
    let (_bob_access, bob_ticket, _bob) = user_ticket(&store, "bob").await;

    let addr = serve(state.clone()).await;
    let mut bob_ws = connect(addr, &bob_ticket).await;

    sqlx::query("ALTER TABLE channels RENAME COLUMN topic TO topic_broken")
        .execute(&pool)
        .await
        .expect("break the column permissions_in_channel queries by name");

    let sent = store
        .send_message(NewMessage::plain(
            channel.id,
            alice,
            MessageId::generate(),
            "hello",
        ))
        .await
        .unwrap();
    state.hub.publish(Event::Message(MessageEvent::Created {
        message: Arc::new(sent.message),
        attachments: Arc::new(Vec::new()),
        forwarded: None,
        app_surface: None,
        code_run: None,
        poll: None,
        embeds: Arc::new(Vec::new()),
        call: None,
        components: Arc::new(Vec::new()),
        lookups: Default::default(),
    }));

    let closed = tokio::time::timeout(Duration::from_secs(2), wait_closed(&mut bob_ws)).await;
    assert!(
        closed.is_ok(),
        "a store error authorizing fan-out must close the connection, not drop the message"
    );
}

/// A burst of cursor events that outruns the ephemeral channel's own capacity
/// must not close the connection or force a resync: dropping a stale cursor
/// is the entire point of splitting it from the durable channel (see
/// `crate::hub`'s own doc comment). Bob's connection skips forward on the
/// ephemeral channel and keeps serving the durable one exactly as before.
///
/// The burst is a tight loop with no `.await` between sends. `#[tokio::test]`
/// defaults to a current-thread runtime, so bob's connection task cannot run
/// at all until this test task yields - the only way to make the channel's
/// own overflow deterministic rather than a race against however fast the
/// connection happens to get scheduled.
#[tokio::test]
async fn ephemeral_lag_skips_forward_without_closing_or_blocking_durable_events() {
    let (store, _guard) = support::new_store("slimm-ws-test").await;
    store
        .create_role(
            "everyone",
            Permissions::VIEW_CHANNEL
                .union(Permissions::SEND_MESSAGES)
                .union(Permissions::USE_CANVAS),
            true,
        )
        .await
        .unwrap();
    let channel = store.create_channel("general", "text").await.unwrap();
    let state = support::app::state(store.clone());

    let (alice_access, _alice_ticket, alice) = user_ticket(&store, "alice").await;
    let (_bob_access, bob_ticket, _bob) = user_ticket(&store, "bob").await;

    let addr = serve(state.clone()).await;
    let mut bob_ws = connect(addr, &bob_ticket).await;

    // Comfortably past any plausible ephemeral capacity, not tied to the exact tuning.
    for _ in 0..5_000 {
        state.hub.publish(Event::Canvas(CanvasEvent::CursorMoved {
            channel_id: channel.id,
            user_id: alice,
            x: 0.0,
            y: 0.0,
            left: false,
        }));
    }

    let uri = format!("/channels/{}/messages", channel.id);
    let response = http::router(state.clone())
        .oneshot(send_request(
            &uri,
            &alice_access,
            json!({ "id": Uuid::now_v7().to_string(), "content": "still here" }),
        ))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);

    // A leftover cursor frame may still surface here; only the durable arrival matters.
    let message_frame = loop {
        let frame = read_frame(&mut bob_ws).await;
        assert_ne!(
            frame["type"], "error",
            "an ephemeral-channel lag must never surface a resync error: {frame}"
        );
        if frame["type"] == "canvas.cursor.moved" {
            continue;
        }
        break frame;
    };
    assert_eq!(
        message_frame["type"], "message.created",
        "the durable event must still arrive after an ephemeral-channel lag: {message_frame}"
    );
    assert_eq!(message_frame["message"]["content"], "still here");
}

/// The mirror of the test above: a lag on the *durable* channel is unchanged
/// by this split and still forces the existing resync-and-close path, since a
/// dropped message, role change or membership change cannot be silently
/// skipped the way a stale cursor can.
#[tokio::test]
async fn durable_lag_still_forces_a_resync_close() {
    let (store, _guard) = support::new_store("slimm-ws-test").await;
    store
        .create_role(
            "everyone",
            Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES),
            true,
        )
        .await
        .unwrap();
    let channel = store.create_channel("general", "text").await.unwrap();
    let state = support::app::state(store.clone());

    let (_bob_access, bob_ticket, _bob) = user_ticket(&store, "bob").await;

    let addr = serve(state.clone()).await;
    let mut bob_ws = connect(addr, &bob_ticket).await;

    // Comfortably past any plausible durable capacity; see the test above for the tight-loop reason.
    for _ in 0..5_000 {
        state.hub.publish(Event::Message(MessageEvent::Deleted {
            channel_id: channel.id,
            message_id: MessageId::generate(),
            op_seq: None,
            batch: None,
        }));
    }

    let frame = read_frame(&mut bob_ws).await;
    assert_eq!(frame["type"], "error");
    assert_eq!(frame["message"], "resync");

    let closed = tokio::time::timeout(Duration::from_secs(2), wait_closed(&mut bob_ws)).await;
    assert!(
        closed.is_ok(),
        "a durable-channel lag must still close the connection"
    );
}

/// A frame that never comes has to fail the test, because nothing else ends a test blocked on the socket.
#[tokio::test]
async fn a_frame_that_never_comes_fails_the_read_instead_of_hanging_it() {
    let (store, _guard) = support::new_store("slimm-ws-test").await;
    let state = support::app::state(store.clone());
    let (ticket, _id) = support::ws::user_ticket_and_id(&store, "alice").await;
    let addr = serve(state).await;
    let mut ws = connect(addr, &ticket).await;

    let read = tokio::spawn(async move {
        loop {
            read_frame_within(&mut ws, Duration::from_millis(300)).await;
        }
    });

    let panic = read.await.expect_err("the read must give up").into_panic();
    let message = panic.downcast_ref::<String>().expect("a formatted panic");
    assert!(message.contains("no frame arrived within"), "{message}");
}
