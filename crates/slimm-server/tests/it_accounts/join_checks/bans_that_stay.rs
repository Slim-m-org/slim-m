// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a ban still says once the account is deleted, or has let go of what it had linked.

use axum::http::StatusCode;
use serde_json::json;

use super::email::{ask, code_for, confirm, mail, mailing};
use super::known_account::{claimed_by, copied, link};
use super::{From, Person, Space, space};
use crate::portal_link::ANN;
use crate::support::portal::Running;
use crate::support::totp_clock::now_ms;

const MONTH: i64 = 30 * 24 * 60 * 60 * 1000;
const UNLINK: (&str, &str) = ("DELETE", "/me/links/discord");
const HOME: From = From {
    address: Some("8.8.4.4"),
    install: Some("install-robin"),
    invite: None,
};
const ADDRESSES: &str = "SELECT COUNT(*) FROM join_addresses";
const DROPPED: &str = "SELECT COUNT(*) FROM join_dropped_links";

async fn delete(space: &Space, person: &Person) {
    let route = format!("/members/{}/account", person.id);
    let (status, why) = space.ask(&space.owner, ("DELETE", &route), None).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{why}");
}

async fn let_back_in(space: &Space, person: &Person) {
    let route = format!("/members/{}/removal", person.id);
    let (status, why) = space.ask(&space.owner, ("DELETE", &route), None).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{why}");
}

async fn is_listed(space: &Space, person: &Person) -> bool {
    let route = ("GET", "/members/removed");
    let (_, all) = space.ask(&space.owner, route, None).await;
    let mut rows = all.as_array().unwrap().iter();
    rows.any(|row| row["user_id"] == *person.id && row["account_deleted"] == true)
}

/// Moves every ban to `ago` before now.
async fn banned_ago(space: &Space, ago: i64) {
    sqlx::query("UPDATE space_removals SET removed_at = ?")
        .bind(now_ms() - ago)
        .execute(&space.pool)
        .await
        .unwrap();
}

async fn sweep(space: &Space, at: i64) {
    space.store.sweep_join_marks(at).await.unwrap();
}

#[tokio::test]
async fn a_banned_person_is_recognised_after_their_account_was_deleted() {
    let space = space("stays-marks").await;
    space.checks(json!({"returning": "auto"})).await;
    let robin = space.join("robin", HOME).await;
    space.ban(&robin).await;
    delete(&space, &robin).await;
    let devices = "SELECT COUNT(*) FROM join_marks WHERE device_id IS NOT NULL
                      AND user_id IN (SELECT id FROM users WHERE deleted_at IS NOT NULL)";
    assert_eq!(space.count(devices).await, 0);
    let back = space.join("back", HOME).await;
    assert_eq!(space.reasons(&back).await, json!(["returning"]));

    assert!(is_listed(&space, &robin).await, "or nobody could lift it");
    let_back_in(&space, &robin).await;
    assert!(!is_listed(&space, &robin).await);
    let left = "SELECT COUNT(*) FROM join_marks
                 WHERE user_id IN (SELECT id FROM users WHERE deleted_at IS NOT NULL)";
    assert_eq!(space.count(left).await, 0);
    let kin = space.join("kin", HOME).await;
    assert!(space.is_in(&kin).await);
}

#[tokio::test]
async fn the_marks_of_a_member_who_was_not_banned_go_with_the_account() {
    let space = space("stays-not").await;
    space.checks(json!({"returning": "auto"})).await;
    let robin = space.join("robin", HOME).await;
    delete(&space, &robin).await;
    assert_eq!(space.count("SELECT COUNT(*) FROM join_marks").await, 0);
}

#[tokio::test]
async fn a_banned_trial_account_is_recognised_after_it_was_swept() {
    let space = space("stays-trial").await;
    space.checks(json!({"returning": "auto"})).await;
    let robin = space.join("robin", HOME).await;
    sqlx::query("INSERT INTO trial_accounts (user_id, created_at, last_seen_at) VALUES (?, 1, 1)")
        .bind(uuid::Uuid::parse_str(&robin.id).unwrap())
        .execute(&space.pool)
        .await
        .unwrap();
    space.ban(&robin).await;
    let now = now_ms();
    let idle = space.store.idle_trial_accounts(now).await.unwrap();
    assert_eq!(idle.len(), 1);
    let closed = space.store.close_idle_trial_account(idle[0], now).await;
    assert!(closed.unwrap().is_some());
    space.store.clear_account(idle[0]).await;
    let back = space.join("back", HOME).await;
    assert_eq!(space.reasons(&back).await, json!(["returning"]));
}

#[tokio::test]
async fn a_ban_keeps_the_proven_address_of_a_deleted_account_for_thirty_days() {
    let (space, mails) = mailing("stays-address").await;
    let robin = space.join("robin", From::default()).await;
    let code = code_for(&space, &mails, &robin, "robin@example.org").await;
    confirm(&space, &robin, &code).await;
    space.ban(&robin).await;
    delete(&space, &robin).await;
    let back = space.join("back", From::default()).await;
    ask(&space, &back, "robin@example.org").await;
    let told = mail(&mails, 1).await.1;
    assert!(told.contains("belongs to an account there"), "{told}");
    assert!(is_listed(&space, &robin).await);

    banned_ago(&space, MONTH - 60_000).await;
    sweep(&space, now_ms()).await;
    assert_eq!(space.count(ADDRESSES).await, 1);
    banned_ago(&space, MONTH + 1).await;
    sweep(&space, now_ms()).await;
    assert_eq!(space.count(ADDRESSES).await, 0);
    assert!(!is_listed(&space, &robin).await, "nothing is left to lift");
}

#[tokio::test]
async fn lifting_a_ban_frees_the_address_of_a_deleted_account_and_no_other() {
    let (space, mails) = mailing("stays-address-lift").await;
    let robin = space.join("robin", From::default()).await;
    let code = code_for(&space, &mails, &robin, "robin@example.org").await;
    confirm(&space, &robin, &code).await;
    space.ban(&robin).await;
    banned_ago(&space, MONTH + 1).await;
    sweep(&space, now_ms()).await;
    let_back_in(&space, &robin).await;
    assert_eq!(space.count(ADDRESSES).await, 1, "the account is there");
    space.ban(&robin).await;
    delete(&space, &robin).await;
    assert_eq!(space.count(ADDRESSES).await, 1);
    let_back_in(&space, &robin).await;
    assert_eq!(space.count(ADDRESSES).await, 0);
}

#[tokio::test]
async fn turning_the_mail_check_off_forgets_every_proven_address() {
    let (space, mails) = mailing("stays-address-off").await;
    let robin = space.join("robin", From::default()).await;
    let code = code_for(&space, &mails, &robin, "robin@example.org").await;
    confirm(&space, &robin, &code).await;
    space.checks(json!({"approval": true})).await;
    assert_eq!(space.count(ADDRESSES).await, 1, "another check is not it");
    space.checks(json!({"email": false})).await;
    assert_eq!(space.count(ADDRESSES).await, 0);
    assert!(space.is_in(&robin).await);
}

/// Somebody who waits for approval, had linked a copied person and let go of them.
async fn linked_and_left(prefix: &str) -> (Space, Running, Person) {
    let (space, running) = copied(prefix, &[ANN.0]).await;
    space
        .checks(json!({"known_account": true, "approval": true}))
        .await;
    let robin = space.join("robin", From::default()).await;
    link(&space, &robin.token, "discord").await;
    assert_eq!(space.steps(&robin).await, json!(["approval"]));
    unlink(&space, &robin).await;
    (space, running, robin)
}

async fn unlink(space: &Space, person: &Person) {
    let (status, why) = space.ask(&person.token, UNLINK, None).await;
    assert!(status.is_success(), "{why}");
}

/// Whether somebody new who links the copied person is taken for them.
async fn is_free(space: &Space, name: &str) -> bool {
    let other = space.join(name, From::default()).await;
    link(space, &other.token, "discord").await;
    let is_known = space.steps(&other).await == json!(["approval"]);
    unlink(space, &other).await;
    is_known
}

#[tokio::test]
async fn a_ban_covers_whom_a_waiting_account_had_linked_and_let_go_of() {
    let (space, _running, robin) = linked_and_left("stays-link").await;
    space.ban(&robin).await;
    assert!(!is_free(&space, "second").await);
    sweep(&space, now_ms() + MONTH + 1).await;
    assert!(!is_free(&space, "third").await, "as long as the ban stands");
    delete(&space, &robin).await;
    assert!(!is_free(&space, "fourth").await);
    assert!(is_listed(&space, &robin).await);
    let_back_in(&space, &robin).await;
    assert!(is_free(&space, "fifth").await);
}

#[tokio::test]
async fn lifting_the_ban_of_a_deleted_account_deletes_the_ids_it_covered() {
    let ids = "SELECT COUNT(*) FROM discord_members";
    let (space, _running, robin) = linked_and_left("stays-ids").await;
    space.ban(&robin).await;
    delete(&space, &robin).await;
    assert_eq!(space.count(ids).await, 1);
    let_back_in(&space, &robin).await;
    assert_eq!(space.count(ids).await + space.count(DROPPED).await, 0);
}

/// Somebody the ban kept from what they wrote is found by those ids, so they go no sooner.
#[tokio::test]
async fn whoever_a_lifted_ban_was_in_the_way_of_gets_what_they_wrote() {
    let ids = "SELECT COUNT(*) FROM discord_members";
    let (space, _running, robin) = linked_and_left("stays-ids-waiting").await;
    space.ban(&robin).await;
    delete(&space, &robin).await;
    space
        .checks(json!({"known_account": false, "approval": false}))
        .await;
    let sam = space.join("sam", From::default()).await;
    link(&space, &sam.token, "discord").await;
    assert_eq!(claimed_by(&space, &sam).await, 0);
    let_back_in(&space, &robin).await;
    assert_eq!(claimed_by(&space, &sam).await, 1);
    assert_eq!(space.count(ids).await, 1, "sam's own");

    space.ban(&sam).await;
    let_back_in(&space, &sam).await;
    assert_eq!(space.count(ids).await, 1, "sam still has an account");
}

#[tokio::test]
async fn a_dropped_link_is_forgotten_once_its_account_is_in_or_after_thirty_days() {
    let (space, _running, robin) = linked_and_left("stays-link-ends").await;
    sweep(&space, now_ms()).await;
    assert_eq!(space.count(DROPPED).await, 1);
    sweep(&space, now_ms() + MONTH + 1).await;
    assert_eq!(space.count(DROPPED).await, 0);

    link(&space, &robin.token, "discord").await;
    unlink(&space, &robin).await;
    link(&space, &robin.token, "discord").await;
    assert_eq!(space.count(DROPPED).await, 1);
    space.accept(&robin).await;
    assert_eq!(claimed_by(&space, &robin).await, 1);
    assert_eq!(space.count(DROPPED).await, 0);
    unlink(&space, &robin).await;
    assert_eq!(space.count(DROPPED).await, 0, "a member's own business");
}

#[tokio::test]
async fn a_step_that_ends_for_everybody_leaves_a_ban_what_it_covers() {
    let (space, _running, robin) = linked_and_left("stays-link-step").await;
    space.ban(&robin).await;
    space
        .checks(json!({"known_account": false, "approval": false}))
        .await;
    assert_eq!(space.count(DROPPED).await, 1);
    let_back_in(&space, &robin).await;
    assert_eq!(space.count(DROPPED).await, 0);
}

#[tokio::test]
async fn somebody_turned_down_leaves_whom_they_had_linked_free() {
    let (space, _running, robin) = linked_and_left("stays-link-declined").await;
    let body = Some(json!({}));
    let status = space.answer(&space.owner, &robin.id, "decline", body).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(space.count(DROPPED).await, 0);
    assert!(is_free(&space, "second").await);
}
