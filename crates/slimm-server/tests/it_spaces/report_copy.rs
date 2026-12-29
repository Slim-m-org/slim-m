// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a report keeps of a message whose words are not in its text, once its author deletes it.

use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use tower::ServiceExt;
use uuid::Uuid;

use crate::support;
use support::app::{TestApp, json_body, register_account};
use support::images;

const WORDS: &str = "the abusive words";

/// The author posts `body`, somebody reports it and the author deletes it; the copy an admin reads.
async fn copy_of(app: &TestApp, route: &str, mut body: Value) -> String {
    let channel = app.general_channel().await;
    let author = &app.member.token;
    body["id"] = json!(Uuid::now_v7());
    let path = format!("/channels/{channel}/{route}");
    let (status, sent) = app.call("POST", &path, author, Some(body)).await;
    assert!(status.is_success(), "{status} {sent}");
    let message = sent["id"].as_str().unwrap();

    let reporter = register_account(&app.store, "carol").await;
    let report = json!({"subject_kind": "message", "subject_id": message, "reason": "abuse"});
    let (status, filed) = app
        .call("POST", "/reports", &reporter.token, Some(report))
        .await;
    assert_eq!(status, StatusCode::OK, "{filed}");
    let path = format!("/channels/{channel}/messages/{message}");
    let (status, gone) = app.call("DELETE", &path, author, None).await;
    assert!(status.is_success(), "{status} {gone}");

    let (_, queue) = app.call("GET", "/reports", &app.admin.token, None).await;
    assert_eq!(queue[0]["id"], filed["id"]);
    queue[0]["snapshot"].as_str().unwrap_or_default().to_owned()
}

async fn upload(app: &TestApp, name: &str) -> String {
    let request = Request::builder()
        .method("POST")
        .uri(format!("/attachments?filename={name}"))
        .header("authorization", format!("Bearer {}", app.member.token))
        .body(Body::from(images::small_png()))
        .unwrap();
    let response = app.router.clone().oneshot(request).await.unwrap();
    assert_eq!(response.status(), StatusCode::CREATED);
    json_body(response).await["id"].as_str().unwrap().to_owned()
}

#[tokio::test]
async fn a_reported_text_is_kept() {
    let app = TestApp::start("report-copy-text").await;
    let copy = copy_of(&app, "messages", json!({"content": WORDS})).await;
    assert_eq!(copy, WORDS);
}

#[tokio::test]
async fn the_words_of_a_reported_forward_are_kept() {
    let app = TestApp::start("report-copy-forward").await;
    let channel = app.general_channel().await;
    let first = json!({"id": Uuid::now_v7(), "content": WORDS});
    let path = format!("/channels/{channel}/messages");
    let (_, first) = app
        .call("POST", &path, &app.member.token, Some(first))
        .await;
    let forward = json!({"content": "", "forwarded_from_id": first["id"]});
    let copy = copy_of(&app, "messages", forward).await;
    assert!(copy.contains(WORDS), "the copy says {copy:?}");
}

#[tokio::test]
async fn the_question_of_a_reported_poll_is_kept() {
    let app = TestApp::start("report-copy-poll").await;
    let poll = json!({"content": "", "question": WORDS, "options": ["yes", "no"]});
    let copy = copy_of(&app, "messages/polls", poll).await;
    assert!(copy.contains(WORDS), "the copy says {copy:?}");
}

#[tokio::test]
async fn a_reported_picture_is_named() {
    let app = TestApp::start("report-copy-picture").await;
    let picture = upload(&app, "abuse.png").await;
    let copy = copy_of(
        &app,
        "messages",
        json!({"content": "", "attachment_ids": [picture]}),
    )
    .await;
    assert!(copy.contains("abuse.png"), "the copy says {copy:?}");
}
