// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A copy that finds a member linked already writes as them only if they may take the person over.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::Options;
use slimm_server::ids::UserId;

use super::api::ask;
use super::claims::{until, written_by};
use super::world::{Side, linked};
use crate::support::overwrite_harness::KNOWN_PASSWORD;

fn small() -> Spec {
    Spec {
        messages: 300,
        people: 12,
        ..Spec::default()
    }
}

/// The busiest person's number, read off a copy of the same made-up server.
async fn somebody(prefix: &str) -> u64 {
    let side = Side::new(prefix, small()).await;
    side.begin_agreed().await;
    side.start(Options::default()).await;
    side.done().await;
    super::claims::busiest(&side).await.0 as u64
}

async fn copy(side: &Side) {
    side.begin_agreed().await;
    side.start(Options::default()).await;
    side.done().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copy_writes_nothing_as_a_guest_until_they_keep_the_account() {
    let discord = somebody("import-guest-probe").await;
    let side = Side::new("import-guest", small()).await;
    side.with_keeper().await;
    let guest = linked(&side, "guest", discord).await;
    sqlx::query("INSERT INTO trial_accounts (user_id, created_at, last_seen_at) VALUES (?, 1, 1)")
        .bind(guest)
        .execute(&side.pool)
        .await
        .unwrap();
    copy(&side).await;
    let copied = UserId(side.id(Kind::User, discord).await);
    assert_eq!(written_by(&side, guest).await, 0);
    let messages = written_by(&side, copied).await;
    assert!(messages > 0);

    let token = side.state.store.open_session(guest, "cli").await.unwrap();
    let password = json!({ "password": KNOWN_PASSWORD });
    let (status, why) = ask(
        &side,
        &token.access_token,
        ("POST", "/account/keep"),
        password,
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{why}");
    until(async || written_by(&side, guest).await == messages).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copy_writes_nothing_as_somebody_the_space_put_out() {
    let discord = somebody("import-out-probe").await;
    let side = Side::new("import-out", small()).await;
    side.with_keeper().await;
    let member = linked(&side, "robin", discord).await;
    let owner = side
        .state
        .store
        .open_session(side.admin, "cli")
        .await
        .unwrap();
    let path = format!("/members/{member}/removal");
    let (status, why) = ask(&side, &owner.access_token, ("PUT", &path), Value::Null).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{why}");
    copy(&side).await;
    let copied = UserId(side.id(Kind::User, discord).await);
    assert_eq!(written_by(&side, member).await, 0);
    let messages = written_by(&side, copied).await;
    assert!(messages > 0);

    let (status, why) = ask(&side, &owner.access_token, ("DELETE", &path), Value::Null).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{why}");
    until(async || written_by(&side, member).await == messages).await;
}
