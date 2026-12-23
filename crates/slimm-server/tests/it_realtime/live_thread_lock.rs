// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Locking a thread reaches the apps of those in it at once, and tells nobody else that it exists.

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::hub::Hub;
use uuid::Uuid;

use crate::support;
use support::app::{TestApp, builder};
use support::ws::{assert_no_frame_of_type, connect, read_frame_of_type, serve, user_ticket};

#[tokio::test]
async fn a_lock_is_told_to_the_people_of_the_thread_only() {
    let hub = Hub::new();
    let app = TestApp::start_with("live-thread-lock", |state| state.hub(hub.clone())).await;
    let state = builder(app.store.clone()).hub(hub).build();
    let admin = app.admin.token.as_str();
    let under = app.create_channel("desk").await;
    let start = format!("/channels/{under}/private-threads");
    let body = json!({"id": Uuid::now_v7(), "name": "ticket", "invitable": false});
    let (status, made) = app.call("POST", &start, admin, Some(body)).await;
    assert_eq!(status, StatusCode::OK, "{made}");
    let thread = made["id"].as_str().unwrap();

    let (inside_token, inside_ticket, inside) = user_ticket(&app.store, "inside").await;
    let (_, outside_ticket, _) = user_ticket(&app.store, "outside").await;
    let member = format!("/channels/{thread}/thread-members/{inside}");
    let (status, said) = app.call("PUT", &member, admin, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{said}");

    let addr = serve(state).await;
    let mut inside_ws = connect(addr, &inside_ticket).await;
    let mut outside_ws = connect(addr, &outside_ticket).await;

    let lock = format!("/channels/{thread}/thread-lock");
    let shut = Some(json!({"locked": true}));
    let (status, said) = app.call("PUT", &lock, admin, shut).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{said}");
    let frame = read_frame_of_type(&mut inside_ws, "overwrite.changed").await;
    assert_eq!(frame["channel_id"], thread);
    let (_, now) = app.call("GET", &lock, &inside_token, None).await;
    assert_eq!(now["locked"], true, "what an app asks for next");
    assert_no_frame_of_type(&mut outside_ws, "overwrite.changed").await;
}
