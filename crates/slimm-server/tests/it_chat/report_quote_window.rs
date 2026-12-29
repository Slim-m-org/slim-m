// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How long a closed report keeps the words it quotes, where the channel has a window of its own.

use axum::http::StatusCode;
use serde_json::{Value, json};
use uuid::Uuid;

use crate::support::app::{TestApp, register_account};

const DAY_MS: i64 = 24 * 60 * 60 * 1000;
const WORDS: &str = "the reported words";

/// A report closed ten days ago about words in a channel with this window, after the sweep.
async fn quote_after(app: &TestApp, space_days: i64, channel_days: Option<i64>) -> Value {
    let channel = app.general_channel().await;
    let path = format!("/channels/{channel}/messages");
    let body = json!({"id": Uuid::now_v7(), "content": WORDS});
    let (_, sent) = app.call("POST", &path, &app.member.token, Some(body)).await;
    let reporter = register_account(&app.store, "carol").await;
    let report = json!({"subject_kind": "message", "subject_id": sent["id"], "reason": "abuse"});
    let (status, filed) = app
        .call("POST", "/reports", &reporter.token, Some(report))
        .await;
    assert_eq!(status, StatusCode::OK, "{filed}");
    let path = format!("/reports/{}", filed["id"].as_str().unwrap());
    let closed = json!({"resolution": "resolved"});
    let (status, _) = app
        .call("PATCH", &path, &app.admin.token, Some(closed))
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    sqlx::query("UPDATE reports SET resolved_at = resolved_at - ?")
        .bind(10 * DAY_MS)
        .execute(&app.pool)
        .await
        .unwrap();

    app.store
        .set_message_retention_days(space_days)
        .await
        .unwrap();
    if let Some(days) = channel_days {
        let path = format!("/channels/{channel}/retention");
        let body = json!({ "retention_days": days });
        let (status, set) = app.call("PUT", &path, &app.admin.token, Some(body)).await;
        assert!(status.is_success(), "{status} {set}");
    }
    app.store.sweep_message_retention().await.unwrap();
    let (_, history) = app
        .call("GET", "/reports/history", &app.admin.token, None)
        .await;
    let entries = history.as_array().unwrap();
    let report = entries.iter().find(|entry| entry["id"] == filed["id"]);
    report.expect("the closed report")["snapshot"].clone()
}

#[tokio::test]
async fn a_quote_goes_with_the_window_of_the_space() {
    let app = TestApp::start("quote-space").await;
    assert_eq!(quote_after(&app, 7, None).await, Value::Null);
}

#[tokio::test]
async fn a_quote_goes_with_the_window_of_its_channel() {
    let app = TestApp::start("quote-channel-short").await;
    assert_eq!(quote_after(&app, 0, Some(7)).await, Value::Null);
}

#[tokio::test]
async fn a_quote_stays_as_long_as_its_channel_keeps_messages() {
    let app = TestApp::start("quote-channel-long").await;
    assert_eq!(quote_after(&app, 7, Some(90)).await, WORDS);
}

/// Review: a channel that keeps everything keeps the quote although the Space has a window.
#[tokio::test]
async fn a_quote_stays_where_the_channel_keeps_everything() {
    let app = TestApp::start("quote-channel-forever").await;
    assert_eq!(quote_after(&app, 7, Some(0)).await, WORDS);
}

/// Review: an open report keeps its quote, and one of a thread follows the channel above it.
#[tokio::test]
async fn an_open_report_keeps_its_quote() {
    let app = TestApp::start("quote-open").await;
    assert_eq!(quote_after(&app, 0, None).await, WORDS);
    sqlx::query("UPDATE reports SET resolved_at = NULL, created_at = 1")
        .execute(&app.pool)
        .await
        .unwrap();
    app.store.set_message_retention_days(1).await.unwrap();
    app.store.sweep_message_retention().await.unwrap();
    let kept: Option<String> = sqlx::query_scalar("SELECT snapshot FROM reports")
        .fetch_one(&app.pool)
        .await
        .unwrap();
    assert_eq!(kept.as_deref(), Some(WORDS));
}

/// Review: once the channel is deleted its own "keep everything" protects nothing any more.
#[tokio::test]
async fn a_quote_of_a_deleted_channel_goes_with_the_window_of_the_space() {
    let app = TestApp::start("quote-channel-gone").await;
    assert_eq!(quote_after(&app, 7, Some(0)).await, WORDS);
    let general = app.general_channel().await;
    app.store.create_channel("other", "text").await.unwrap();
    let path = format!("/channels/{general}");
    let (status, _) = app.call("DELETE", &path, &app.admin.token, None).await;
    assert!(status.is_success(), "{status}");
    app.store.sweep_message_retention().await.unwrap();
    let kept: Option<String> = sqlx::query_scalar("SELECT snapshot FROM reports")
        .fetch_one(&app.pool)
        .await
        .unwrap();
    assert_eq!(kept, None);
}
