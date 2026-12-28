// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whoever waits for more than the rules for thirty days is cleaned up, and nobody else is.

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::http::join_requests::close_overdue;
use slimm_server::store::WAIT_AT_MOST_MS;

use super::{From, space};
use crate::support::app;
use crate::support::totp_clock::now_ms;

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
