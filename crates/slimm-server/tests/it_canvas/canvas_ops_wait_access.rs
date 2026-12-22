// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A parked ops long poll is answered again against the caller's access once an op wakes it.

use std::time::Duration;

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::permissions::Permissions;
use tower::ServiceExt;
use uuid::Uuid;

use crate::support;
use support::app::{json_body_or_null, request_authed as request};

#[tokio::test]
async fn a_poll_parked_before_the_member_lost_the_board_does_not_return_the_op_that_woke_it() {
    let (store, _guard) = support::new_store("slimm-canvas-ops-wait-access").await;
    store
        .create_role(
            "everyone",
            Permissions::VIEW_CHANNEL.union(Permissions::USE_CANVAS),
            true,
        )
        .await
        .unwrap();
    let alice = store.create_user("alice", "Alice").await.unwrap();
    store.bootstrap_deployment(alice.id).await.unwrap();
    let alice_token = store
        .open_session(alice.id, "dev")
        .await
        .unwrap()
        .access_token;
    let bob = store.create_user("bob", "Bob").await.unwrap();
    let bob_token = store
        .open_session(bob.id, "dev")
        .await
        .unwrap()
        .access_token;
    let channel = store.create_channel("board", "canvas").await.unwrap().id;
    let app = support::app::router(store.clone());

    let parked = tokio::spawn({
        let app = app.clone();
        let uri = format!("/channels/{channel}/canvas/ops?after_seq=0&wait=10");
        async move { app.oneshot(request("GET", &uri, &bob_token, None)).await }
    });
    tokio::time::sleep(Duration::from_millis(300)).await;

    store
        .set_member_overwrite(
            channel,
            bob.id,
            Permissions::NONE,
            Permissions::VIEW_CHANNEL,
        )
        .await
        .unwrap();
    let note = json!({
        "id": Uuid::now_v7().to_string(), "kind": "note",
        "x": 1.0, "y": 1.0, "w": 100.0, "h": 60.0,
        "props": { "text": "private", "color": "annotation" },
    });
    let placed = app
        .oneshot(request(
            "POST",
            &format!("/channels/{channel}/canvas/objects"),
            &alice_token,
            Some(note),
        ))
        .await
        .unwrap();
    assert_eq!(placed.status(), StatusCode::CREATED);

    let answer = parked.await.unwrap().unwrap();
    let status = answer.status();
    let body = json_body_or_null(answer).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
}
