// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What an admin is told where the operator has not allowed link previews, and what the others
//! hear when the switch moves.

use std::time::Duration;

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::config::Config;
use slimm_server::http::link_preview::LinkPreviews;

use crate::support::app::TestApp;
use crate::support::ws::{Client, connect, serve_router, settle, wait_for_frame};

const SWITCH: &str = "/space/link-previews";

async fn member_live(app: &TestApp) -> Client {
    let (_, ticket) = app
        .call("POST", "/auth/ws-ticket", &app.member.token, None)
        .await;
    let addr = serve_router(app.router.clone()).await;
    let mut live = connect(addr, ticket["ticket"].as_str().unwrap()).await;
    settle(&mut live).await;
    live
}

async fn hears_of_a_setting(live: &mut Client) -> bool {
    wait_for_frame(live, "space.settings_changed", Duration::from_secs(1))
        .await
        .is_some()
}

#[tokio::test]
async fn an_admin_is_told_that_the_operator_has_to_allow_previews() {
    let app = TestApp::start_with("previews-ceiling", |state| {
        state.link_previews(LinkPreviews::new(&Config::default(), [1; 32]))
    })
    .await;
    let on = Some(json!({"enabled": true}));
    let (status, answer) = app.call("PATCH", SWITCH, &app.admin.token, on).await;
    assert_eq!(status, StatusCode::OK, "{answer}");
    assert_eq!(answer["enabled"], false);
    let (_, read) = app
        .call("GET", "/space/settings", &app.admin.token, None)
        .await;
    assert_eq!(read["link_previews_allowed"], false, "{read}");
}

#[tokio::test]
async fn an_admin_is_told_that_the_operator_has_to_allow_encrypted_calls() {
    let app = TestApp::start("encrypted-ceiling").await;
    let on = Some(json!({"allowed": true}));
    let path = "/space/encrypted-calls";
    let (status, _) = app.call("PATCH", path, &app.admin.token, on).await;
    assert_eq!(status, StatusCode::NOT_IMPLEMENTED);
    let (_, read) = app.call("GET", path, &app.admin.token, None).await;
    assert_eq!(read["available"], "off");
}

#[tokio::test]
async fn everybody_hears_that_previews_were_switched_off() {
    let app = TestApp::start_with("previews-news", |state| {
        state.link_previews(LinkPreviews::for_test())
    })
    .await;
    let mut live = member_live(&app).await;
    let off = Some(json!({"enabled": false}));
    let (status, _) = app.call("PATCH", SWITCH, &app.admin.token, off).await;
    assert_eq!(status, StatusCode::OK);
    assert!(hears_of_a_setting(&mut live).await);
}

#[tokio::test]
async fn everybody_hears_that_the_file_limit_moved() {
    let app = TestApp::start("limit-news").await;
    let mut live = member_live(&app).await;
    let limit = Some(json!({"max_bytes": 0}));
    let path = "/space/attachment-limit";
    let (status, answer) = app.call("PATCH", path, &app.admin.token, limit).await;
    assert_eq!(status, StatusCode::OK, "{answer}");
    assert!(hears_of_a_setting(&mut live).await);
}
