// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whoever waits for more than the rules for thirty days is cleaned up, and nobody else is.

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::http::join_requests::close_overdue;
use slimm_server::store::WAIT_AT_MOST_MS;

use super::{From, Space, space};
use crate::support::app;
use crate::support::totp_clock::now_ms;

/// The settings were saved long ago.
async fn long_ago(space: &Space) {
    sqlx::query("UPDATE space_settings SET join_checks_since = 1")
        .execute(&space.pool)
        .await
        .unwrap();
}

#[tokio::test]
async fn only_those_who_waited_too_long_are_deleted() {
    let space = space("join-overdue").await;
    space.rules().await;
    let reads = space.join("reads", From::default()).await;
    space.checks(json!({"approval": true})).await;
    let old = space.join("old", From::default()).await;
    let new = space.join("new", From::default()).await;
    sqlx::query("UPDATE pending_members SET since = ? WHERE user_id != ?")
        .bind(now_ms() - WAIT_AT_MOST_MS - 1)
        .bind(uuid::Uuid::parse_str(&new.id).unwrap())
        .execute(&space.pool)
        .await
        .unwrap();
    long_ago(&space).await;
    let state = app::state(space.store.clone());
    assert_eq!(close_overdue(&state, now_ms()).await, 1);
    let (status, _) = space.ask(&old.token, ("GET", "/join/status"), None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(space.steps(&new).await, json!(["rules", "approval"]));
    assert_eq!(
        space.steps(&reads).await,
        json!(["rules"]),
        "the rules may wait for ever"
    );
    assert_eq!(close_overdue(&state, now_ms()).await, 0);
}

#[tokio::test]
async fn the_time_runs_only_once_somebody_has_saved_the_settings() {
    let space = space("join-overdue-clock").await;
    sqlx::query("UPDATE space_settings SET join_approval = 1")
        .execute(&space.pool)
        .await
        .unwrap();
    let robin = space.join("robin", From::default()).await;
    sqlx::query("UPDATE pending_members SET since = 1")
        .execute(&space.pool)
        .await
        .unwrap();
    let state = app::state(space.store.clone());
    assert_eq!(close_overdue(&state, now_ms()).await, 0);
    assert!(space.status(&robin).await.get("expires_at").is_none());
    assert_eq!(space.requests().await[0]["expires_at"], json!(null));

    let before = now_ms();
    space.checks(json!({"approval": true})).await;
    let expires_at = space.status(&robin).await["expires_at"].as_i64().unwrap();
    assert!(expires_at >= before + WAIT_AT_MOST_MS);
    assert_eq!(space.requests().await[0]["expires_at"], expires_at);
    assert_eq!(close_overdue(&state, now_ms()).await, 0);
    space.checks(json!({"approval": true})).await;
    assert_eq!(
        space.status(&robin).await["expires_at"],
        expires_at,
        "saving again does not start it over"
    );
    assert_eq!(close_overdue(&state, expires_at).await, 1);
}

#[tokio::test]
async fn a_banned_account_is_not_cleaned_up_and_waits_anew_after_the_ban() {
    let space = space("join-overdue-ban").await;
    space.checks(json!({"approval": true})).await;
    let robin = space.join("robin", From::default()).await;
    let ban = Some(json!({"ban": true}));
    space.answer(&space.owner, &robin.id, "decline", ban).await;
    sqlx::query("UPDATE pending_members SET since = 1")
        .execute(&space.pool)
        .await
        .unwrap();
    let state = app::state(space.store.clone());
    long_ago(&space).await;
    assert_eq!(
        close_overdue(&state, now_ms()).await,
        0,
        "a ban keeps the name"
    );
    let route = format!("/members/{}/removal", robin.id);
    space.ask(&space.owner, ("DELETE", &route), None).await;
    assert_eq!(
        close_overdue(&state, now_ms()).await,
        0,
        "their time starts again"
    );
    assert_eq!(space.reasons(&robin).await, json!(["approval"]));
}

/// Review: the hourly pass may not skip whoever waited too long because the idle guests cannot be listed.
#[tokio::test]
async fn whoever_waited_too_long_goes_although_idle_guests_cannot_be_listed() {
    for broken in [false, true] {
        let space = space("join-overdue-beside").await;
        space.checks(json!({"approval": true})).await;
        let old = space.join("old", From::default()).await;
        sqlx::query("UPDATE pending_members SET since = 1")
            .execute(&space.pool)
            .await
            .unwrap();
        long_ago(&space).await;
        if broken {
            sqlx::query("DROP VIEW sweepable_trials")
                .execute(&space.pool)
                .await
                .unwrap();
        }
        let state = app::state(space.store.clone());
        slimm_server::http::trial_accounts::run_sweep_pass(&state, now_ms()).await;
        let (status, _) = space.ask(&old.token, ("GET", "/join/status"), None).await;
        assert_eq!(
            status,
            StatusCode::UNAUTHORIZED,
            "guests unlisted: {broken}"
        );
    }
}
