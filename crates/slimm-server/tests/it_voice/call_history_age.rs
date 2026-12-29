// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How long the server knows who was in a call: the privacy page says 30 days.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::voice::VoiceService;
use tower::ServiceExt;

use crate::support::app::TestApp;
use crate::support::livekit_webhook::webhook_request;

const API_KEY: &str = "APItestkey";
const API_SECRET: &str = "a-test-secret-of-at-least-32-characters";
const DAY_MS: i64 = 24 * 60 * 60 * 1000;

/// An admin and a member joined and left a call `days` ago, and every sweep about calls has run since.
async fn call_of(prefix: &str, days: i64) -> (TestApp, String) {
    let app = TestApp::start_with(prefix, |state| {
        state.voice(VoiceService::for_test(
            "http://127.0.0.1:1",
            API_KEY,
            API_SECRET,
        ))
    })
    .await;
    let lounge = app
        .store
        .create_channel("lounge", "voice")
        .await
        .unwrap()
        .id;
    let (admin, member) = (app.admin.id.to_string(), app.member.id.to_string());
    for (event, who) in [
        ("participant_joined", &admin),
        ("participant_joined", &member),
        ("participant_left", &member),
        ("participant_left", &admin),
    ] {
        let body = json!({
            "event": event,
            "room": { "name": format!("channel-{lounge}") },
            "participant": { "identity": who, "sid": format!("PA_{who}") },
        });
        let request = webhook_request(body, API_KEY, API_SECRET);
        let answer = app.router.clone().oneshot(request).await.unwrap();
        assert_eq!(answer.status(), StatusCode::NO_CONTENT);
    }
    for sql in [
        // The joins go back ten minutes more: a call over in an instant is not listed at all.
        "UPDATE voice_call_events SET at = at - ?1 - iif(kind = 'joined', 600000, 0)",
        "UPDATE voice_sessions SET joined_at = joined_at - ?1, left_at = left_at - ?1",
    ] {
        let aged = sqlx::query(sql).bind(days * DAY_MS).execute(&app.pool);
        assert!(aged.await.unwrap().rows_affected() > 0, "{sql}");
    }
    app.store.sweep_voice_events().await.unwrap();
    app.store.sweep_voice_sessions().await.unwrap();
    (app, lounge.to_string())
}

async fn recent_calls(app: &TestApp, channel: &str) -> usize {
    let path = format!("/channels/{channel}/voice/calls");
    let (status, answer) = app.call("GET", &path, &app.member.token, None).await;
    assert_eq!(status, StatusCode::OK, "{answer}");
    answer["calls"].as_array().map_or(0, Vec::len)
}

#[tokio::test]
async fn a_call_of_last_week_is_known() {
    let (app, lounge) = call_of("call-age-week", 7).await;
    assert_eq!(recent_calls(&app, &lounge).await, 1);
}

#[tokio::test]
async fn nobody_can_tell_after_a_month_who_was_in_a_call() {
    let (app, lounge) = call_of("call-age-month", 31).await;
    assert_eq!(recent_calls(&app, &lounge).await, 0);
    let left = app.store.closed_voice_sessions_after(0, 10).await.unwrap();
    let left: Vec<Value> = left
        .iter()
        .map(|s| json!({"user": s.user_id.to_string(), "channel": s.channel_id.to_string(), "joined": s.joined_at, "left": s.left_at}))
        .collect();
    assert!(left.is_empty(), "a module can still read {left:?}");
}

#[tokio::test]
async fn a_backlog_longer_than_one_portion_goes_in_one_sweep() {
    let app = TestApp::start("call-age-backlog").await;
    let lounge = app
        .store
        .create_channel("lounge", "voice")
        .await
        .unwrap()
        .id;
    for sql in [
        "INSERT INTO voice_sessions (user_id, channel_id, sid, joined_at, left_at)
         SELECT ?1, ?2, 's' || value, 1, 2 FROM numbers",
        "INSERT INTO voice_call_events (user_id, channel_id, at, kind)
         SELECT ?1, ?2, value, 'joined' FROM numbers",
    ] {
        let sql = format!(
            "WITH RECURSIVE numbers(value) AS
               (SELECT 1 UNION ALL SELECT value + 1 FROM numbers WHERE value < 1201) {sql}"
        );
        let filled = sqlx::query(sqlx::AssertSqlSafe(sql))
            .bind(app.member.id)
            .bind(lounge);
        assert_eq!(
            filled.execute(&app.pool).await.unwrap().rows_affected(),
            1201
        );
    }
    assert_eq!(app.store.sweep_voice_sessions().await.unwrap(), 1201);
    assert_eq!(app.store.sweep_voice_events().await.unwrap(), 1201);
}
