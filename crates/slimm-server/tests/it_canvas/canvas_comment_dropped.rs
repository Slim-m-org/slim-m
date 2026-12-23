// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A comment write whose request is dropped after it committed is still announced once.
//!
//! The client's retry sees the comment already stored and publishes nothing, so the dropped attempt's frame is the only signal.

use serde_json::{Value, json};
use slimm_server::hub::{CanvasEvent, Event, Hub};
use tower::ServiceExt;
use uuid::Uuid;

use crate::support;
use support::app::{json_body, request_authed as request};
use support::dropped::{count_events, drop_after_commit};

#[tokio::test]
async fn a_comment_dropped_after_it_committed_is_still_announced() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-comment-dropped").await;
    let hub = Hub::new();
    let app = support::app::builder(store.clone())
        .hub(hub.clone())
        .router();
    let user = store.create_user("alice", "Alice").await.unwrap();
    store.bootstrap_deployment(user.id).await.unwrap();
    let token = store
        .open_session(user.id, "dev")
        .await
        .unwrap()
        .access_token;
    let channel = store.create_channel("board", "canvas").await.unwrap().id;
    let note = json!({
        "id": Uuid::now_v7().to_string(), "kind": "note",
        "x": 1.0, "y": 1.0, "w": 100.0, "h": 60.0,
        "props": { "text": "hi", "color": "annotation" },
    });
    let placed = app
        .clone()
        .oneshot(request(
            "POST",
            &format!("/channels/{channel}/canvas/objects"),
            &token,
            Some(note),
        ))
        .await
        .unwrap();
    let object = json_body(placed).await["id"].as_str().unwrap().to_owned();
    let mut events = hub.subscribe();

    let uri = format!("/channels/{channel}/canvas/objects/{object}/comments");
    let body: Value = json!({ "id": Uuid::now_v7().to_string(), "body": "hello" });
    let comment = app
        .clone()
        .oneshot(request("POST", &uri, &token, Some(body.clone())));
    drop_after_commit(comment, || {
        let pool = pool.clone();
        async move {
            let stored: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM canvas_comments")
                .fetch_one(&pool)
                .await
                .unwrap();
            stored > 0
        }
    })
    .await;

    let retry = app
        .oneshot(request("POST", &uri, &token, Some(body)))
        .await
        .unwrap();
    assert!(retry.status().is_success(), "{}", retry.status());
    let announced = count_events(&mut events, 1, |event| {
        matches!(event, Event::Canvas(CanvasEvent::CommentChanged { .. }))
    })
    .await;
    assert_eq!(announced, 1, "a stored comment nobody else was told about");
}
