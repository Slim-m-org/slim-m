// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET /members/last-online`: when each member was last connected, for an admin.

use axum::http::StatusCode;
use serde_json::Value;

use crate::support;
use support::app::TestApp;

fn last_online(body: &Value, user: &str) -> Option<i64> {
    body.as_array()
        .expect("an array")
        .iter()
        .find(|entry| entry["user_id"] == user)
        .and_then(|entry| entry["last_online_at"].as_i64())
}

#[tokio::test]
async fn an_admin_reads_the_newest_connection_and_a_member_is_refused() {
    let app = TestApp::start("slimm-member-last-online").await;
    let member = app.member.id.to_string();

    let (status, _) = app
        .call("GET", "/members/last-online", &app.member.token, None)
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN);

    let (status, body) = app
        .call("GET", "/members/last-online", &app.admin.token, None)
        .await;
    assert_eq!(status, StatusCode::OK);
    let signed_in = last_online(&body, &member).expect("a signed-in member has a time");

    let later = signed_in + 3_600_000;
    app.store
        .stamp_last_online(app.member.id, later)
        .await
        .unwrap();
    let (_, body) = app
        .call("GET", "/members/last-online", &app.admin.token, None)
        .await;
    assert_eq!(last_online(&body, &member), Some(later));

    app.store
        .stamp_last_online(app.member.id, signed_in)
        .await
        .unwrap();
    let (_, body) = app
        .call("GET", "/members/last-online", &app.admin.token, None)
        .await;
    assert_eq!(
        last_online(&body, &member),
        Some(later),
        "a stamp never moves backwards"
    );
}
