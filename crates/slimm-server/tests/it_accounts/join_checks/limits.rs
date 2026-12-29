// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The first hours of a new account start when it is let in, whichever way that happens.

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::ids::UserId;

use super::email::{code_for, confirm, mailing};
use super::known_account::{copied, link};
use super::{From, Person, Space, space};
use crate::portal_link::ANN;

/// What an open Space holds a new account back for when nothing else was chosen.
const A_DAY: i64 = 86_400;

fn id_of(person: &Person) -> UserId {
    UserId(person.id.parse().unwrap())
}

/// Registered and waiting for two days, so that a clock started then would have run out.
async fn waits_since_long_ago(space: &Space) -> Person {
    let robin = space.join("robin", From::default()).await;
    sqlx::query("UPDATE users SET created_at = created_at - 2 * 86400000 WHERE id = ?")
        .bind(id_of(&robin))
        .execute(&space.pool)
        .await
        .unwrap();
    assert_eq!(left(space, &robin).await, Some(A_DAY), "it has not begun");
    robin
}

async fn left(space: &Space, person: &Person) -> Option<i64> {
    let left = space.store.new_account_seconds_left(id_of(person)).await;
    left.unwrap()
}

/// The clock began just now, and is over a day later.
async fn begins_now(space: &Space, person: &Person) {
    let let_in_at: Option<i64> = sqlx::query_scalar("SELECT let_in_at FROM users WHERE id = ?")
        .bind(id_of(person))
        .fetch_one(&space.pool)
        .await
        .unwrap();
    assert!(let_in_at.is_some(), "nothing says when they were let in");
    assert!(space.is_in(person).await);
    let left = left(space, person).await;
    assert!(
        left.is_some_and(|left| (A_DAY - 60..=A_DAY).contains(&left)),
        "{left:?}"
    );
    sqlx::query("UPDATE users SET let_in_at = let_in_at - 86400000 WHERE id = ?")
        .bind(id_of(person))
        .execute(&space.pool)
        .await
        .unwrap();
    let left = space.store.new_account_seconds_left(id_of(person)).await;
    assert_eq!(left.unwrap(), None, "and it ends a day later");
}

#[tokio::test]
async fn it_starts_when_somebody_accepts_them() {
    let space = space("limit-accept").await;
    space.checks(json!({"approval": true})).await;
    let robin = waits_since_long_ago(&space).await;
    assert_eq!(space.accept(&robin).await, StatusCode::NO_CONTENT);
    begins_now(&space, &robin).await;
}

#[tokio::test]
async fn it_starts_when_a_changed_setting_lets_them_in() {
    let space = space("limit-setting").await;
    space.checks(json!({"approval": true})).await;
    let robin = waits_since_long_ago(&space).await;
    space.checks(json!({"approval": false})).await;
    begins_now(&space, &robin).await;
}

#[tokio::test]
async fn it_starts_with_a_confirmed_address() {
    let (space, mails) = mailing("limit-email").await;
    let robin = waits_since_long_ago(&space).await;
    let code = code_for(&space, &mails, &robin, "robin@example.org").await;
    let (status, body) = confirm(&space, &robin, &code).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    begins_now(&space, &robin).await;
}

#[tokio::test]
async fn it_starts_with_the_old_account() {
    let (space, _running) = copied("limit-link", &[ANN.0]).await;
    space.checks(json!({"known_account": true})).await;
    let robin = waits_since_long_ago(&space).await;
    assert_eq!(link(&space, &robin.token, "discord").await, StatusCode::OK);
    begins_now(&space, &robin).await;
}

#[tokio::test]
async fn it_starts_with_the_rules_when_they_are_the_last_step() {
    let space = space("limit-rules").await;
    space.rules().await;
    space.checks(json!({"approval": true})).await;
    let robin = waits_since_long_ago(&space).await;
    assert_eq!(space.accept(&robin).await, StatusCode::NO_CONTENT);
    assert_eq!(
        left(&space, &robin).await,
        Some(A_DAY),
        "the rules are open"
    );
    let route = ("POST", "/space/rules/accept");
    let (status, why) = space.ask(&robin.token, route, None).await;
    assert!(status.is_success(), "{why}");
    begins_now(&space, &robin).await;
}

#[tokio::test]
async fn it_starts_when_the_rules_are_no_longer_asked_for() {
    let space = space("limit-gate").await;
    space.rules().await;
    let robin = waits_since_long_ago(&space).await;
    let gate = json!({ "enabled": false, "rules": "be kind", "rules_channel_id": null,
        "joins_paused": false });
    let route = ("PUT", "/space/join-gate");
    let (status, why) = space.ask(&space.owner, route, Some(gate)).await;
    assert!(status.is_success(), "{why}");
    begins_now(&space, &robin).await;
}
