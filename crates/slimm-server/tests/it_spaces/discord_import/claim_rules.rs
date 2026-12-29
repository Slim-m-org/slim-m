// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A copy that finds a member linked already writes as them only if they may take the person over.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::{Options, sweep};
use slimm_server::ids::UserId;

use super::api::ask;
use super::claims::{until, written_by};
use super::removal::removed;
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

/// Whether the last copy gave `who` anything: messages, and the person.
async fn given(side: &Side, who: UserId) -> (i64, i64) {
    sweep(&side.state).await.unwrap();
    let held = sqlx::query_scalar("SELECT COUNT(*) FROM discord_members WHERE user_id = ?")
        .bind(who)
        .fetch_one(&side.pool)
        .await
        .unwrap();
    (written_by(side, who).await as i64, held)
}

async fn put_out(side: &Side, who: UserId) {
    let owner = side.state.store.open_session(side.admin, "cli");
    let owner = owner.await.unwrap().access_token;
    let path = format!("/members/{who}/removal");
    let (status, why) = ask(side, &owner, ("PUT", &path), Value::Null).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{why}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_later_copy_gives_somebody_put_out_to_nobody() {
    let discord = somebody("import-later-probe").await;
    let side = Side::new("import-later", small()).await;
    side.with_keeper().await;
    copy(&side).await;
    let copied = UserId(side.id(Kind::User, discord).await);
    put_out(&side, copied).await;
    let other = linked(&side, "other", discord).await;
    copy(&side).await;
    assert_eq!(given(&side, other).await, (0, 0));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_member_stays_who_they_are_when_they_could_no_longer_become_them() {
    let discord = somebody("import-already-probe").await;
    let side = Side::new("import-already", small()).await;
    side.with_keeper().await;
    let member = linked(&side, "robin", discord).await;
    copy(&side).await;
    sqlx::query("INSERT INTO trial_accounts (user_id, created_at, last_seen_at) VALUES (?, 1, 1)")
        .bind(member)
        .execute(&side.pool)
        .await
        .unwrap();
    copy(&side).await;
    let split: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM imported_people WHERE snowflake = ?")
        .bind(discord as i64)
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert_eq!(split, 0, "no second account stands for them");
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_the_source_banned_is_not_the_member_who_linked_them_first() {
    let side = Side::new("import-source-ban", small()).await;
    side.with_keeper().await;
    let people = side.fake.world().people;
    let banned = (1..).find(|n| people.is_banned(*n)).unwrap();
    let discord = people.id(banned);
    let member = linked(&side, "robin", discord).await;
    copy(&side).await;
    assert_eq!(given(&side, member).await, (0, 0));
    let copied = UserId(side.id(Kind::User, discord).await);
    assert!(written_by(&side, copied).await > 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn taking_the_copy_out_again_forgets_nobody_who_was_put_out() {
    let discord = somebody("import-removal-probe").await;
    let side = Side::new("import-removal-ban", small()).await;
    side.with_keeper().await;
    let member = linked(&side, "robin", discord).await;
    copy(&side).await;
    put_out(&side, member).await;
    let guild = side.status().await.guild.unwrap().1;
    let imports = side.imports();
    imports
        .remove(&side.state, side.admin, &guild)
        .await
        .unwrap();
    removed(&side).await;
    let store = &side.state.store;
    store.unlink_account(member, "discord").await.unwrap();
    let other = linked(&side, "other", discord).await;
    copy(&side).await;
    assert_eq!(given(&side, other).await, (0, 0));
}

#[tokio::test(flavor = "multi_thread")]
async fn taking_the_copy_out_again_keeps_a_ban_on_the_copied_account() {
    let discord = somebody("import-copied-ban-probe").await;
    let side = Side::new("import-copied-ban", small()).await;
    side.with_keeper().await;
    copy(&side).await;
    let copied = UserId(side.id(Kind::User, discord).await);
    put_out(&side, copied).await;
    let guild = side.status().await.guild.unwrap().1;
    let imports = side.imports();
    imports
        .remove(&side.state, side.admin, &guild)
        .await
        .unwrap();
    removed(&side).await;
    let other = linked(&side, "other", discord).await;
    copy(&side).await;
    assert_eq!(given(&side, other).await, (0, 0));
}
