// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Review probes for the guest sign-up key and the invite role.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::hub::Event;
use slimm_server::permissions::Permissions;

use super::trial_accounts::{World, world};
use crate::support::app::{call, register_account};

const KEY: &str = "a-secret-the-app-made-for-this-sign-up-0001";

fn guest(code: &str, name: &str) -> Value {
    json!({ "invite_code": code, "username": name, "device_name": "phone", "signup_key": KEY })
}

async fn ask(w: &World, body: Value) -> (StatusCode, Value) {
    call(&w.router, "POST", "/auth/trial", None, Some(body)).await
}

async fn put_out(w: &World, id: &str, may_return: bool) {
    let path = format!("/members/{id}/removal");
    let body = json!({ "may_return": may_return });
    let (status, answer) = call(&w.router, "PUT", &path, Some(&w.admin), Some(body.clone())).await;
    if status == StatusCode::METHOD_NOT_ALLOWED {
        let (status, answer) = call(&w.router, "POST", &path, Some(&w.admin), Some(body)).await;
        assert!(status.is_success(), "{status} {answer}");
        return;
    }
    assert!(status.is_success(), "{status} {answer}");
}

#[tokio::test]
async fn a_kicked_guest_does_not_slip_back_in_unannounced() {
    let w = world(true).await;
    let code = w.invite(true).await;
    let (_, made) = ask(&w, guest(&code, "visitor")).await;
    put_out(&w, made["user_id"].as_str().unwrap(), true).await;
    let mut news = w.state.hub.subscribe();
    let (status, answer) = ask(&w, guest(&code, "visitor")).await;
    let mut told = false;
    while let Ok(event) = news.try_recv() {
        told |= matches!(event, Event::MemberJoined(_) | Event::JoinRequestsChanged);
    }
    assert!(
        status != StatusCode::OK || told,
        "back in silently: {answer}"
    );
}

#[tokio::test]
async fn a_banned_guest_stays_out() {
    let w = world(true).await;
    let code = w.invite(true).await;
    let (_, made) = ask(&w, guest(&code, "visitor")).await;
    put_out(&w, made["user_id"].as_str().unwrap(), false).await;
    let (status, answer) = ask(&w, guest(&code, "visitor")).await;
    eprintln!("banned: {status} {answer}");
    assert_eq!(status, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn a_deleted_guest_is_not_found_by_the_key() {
    let w = world(true).await;
    let code = w.invite(true).await;
    let (_, made) = ask(&w, guest(&code, "visitor")).await;
    let token = made["access_token"].as_str().unwrap();
    let (status, answer) = call(
        &w.router,
        "DELETE",
        "/account",
        Some(token),
        Some(json!({})),
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{answer}");
    let (status, again) = ask(&w, guest(&code, "visitor")).await;
    eprintln!("deleted: {status}");
    assert!(status != StatusCode::OK || again["user_id"] != made["user_id"]);
}

#[tokio::test]
async fn a_withdrawn_invite_and_switched_off_guests() {
    let w = world(true).await;
    let code = w.invite(true).await;
    let (_, made) = ask(&w, guest(&code, "visitor")).await;
    let path = format!("/invites/{code}");
    call(&w.router, "DELETE", &path, Some(&w.admin), None).await;
    let (withdrawn, _) = ask(&w, guest(&code, "visitor")).await;
    w.set_setting(false).await;
    let (off, _) = ask(&w, guest(&code, "visitor")).await;
    eprintln!("withdrawn {withdrawn}, off {off}, made {}", made["user_id"]);
}

#[tokio::test]
async fn a_guest_who_waits_still_waits_after_pressing_again() {
    let w = world(true).await;
    let checks = json!({ "approval": true, "invite_counts": false });
    let (status, answer) = call(
        &w.router,
        "PATCH",
        "/space/join-checks",
        Some(&w.admin),
        Some(checks),
    )
    .await;
    assert!(status.is_success(), "{status} {answer}");
    let code = w.invite(true).await;
    let (status, made) = ask(&w, guest(&code, "visitor")).await;
    assert_eq!(status, StatusCode::OK, "{made}");
    let (status, again) = ask(&w, guest(&code, "visitor")).await;
    assert_eq!(status, StatusCode::OK, "{again}");
    let token = again["access_token"].as_str().unwrap();
    let (status, answer) = call(&w.router, "GET", "/channels", Some(token), None).await;
    eprintln!("waiting: {status} {answer}");
    assert!(
        status == StatusCode::FORBIDDEN || answer == json!([]),
        "{status} {answer}"
    );
}

#[tokio::test]
async fn two_presses_at_once_end_in_one_account() {
    let w = world(true).await;
    let code = w.invite(true).await;
    let (a, b) = tokio::join!(ask(&w, guest(&code, "v")), ask(&w, guest(&code, "v")));
    eprintln!("at once: {} {}", a.0, b.0);
    let (status, third) = ask(&w, guest(&code, "v")).await;
    assert_eq!(status, StatusCode::OK, "{third}");
    assert_eq!(w.store.invite(&code).await.unwrap().unwrap().uses, 1);
}

async fn role_invite(w: &World, by: &str, role: &str, more: Value) -> String {
    let mut body = json!({ "role_grant": role });
    body.as_object_mut()
        .unwrap()
        .extend(more.as_object().unwrap().clone());
    let (status, made) = call(&w.router, "POST", "/invites", Some(by), Some(body)).await;
    assert_eq!(status, StatusCode::OK, "{made}");
    made["code"].as_str().unwrap().to_owned()
}

#[tokio::test]
async fn an_invite_role_follows_what_its_maker_and_taker_may_do_now() {
    let w = world(true).await;
    let store = &w.store;
    let maker = register_account(store, "maker").await;
    let nia = register_account(store, "nia").await;
    let sam = register_account(store, "sam").await;
    let boss = Permissions::MANAGE_ROLES.union(Permissions::CREATE_INVITE);
    let boss = store.create_role("Boss", boss, false).await.unwrap();
    let low = store
        .create_role("Low", Permissions::NONE, false)
        .await
        .unwrap();
    store.assign_role(maker.id, boss).await.unwrap();
    let take = |code: String, token: String| {
        let router = w.router.clone();
        async move {
            let path = format!("/invites/{code}/role");
            call(&router, "POST", &path, Some(&token), None).await
        }
    };
    let look = |code: String, token: String| {
        let router = w.router.clone();
        async move {
            let path = format!("/invites/{code}/check");
            call(&router, "GET", &path, Some(&token), None).await.1
        }
    };

    let one = role_invite(&w, &maker.token, &low.to_string(), json!({ "max_uses": 1 })).await;
    let (guest_token, _) = w.trial("visitor").await;
    let (status, answer) = take(one.clone(), guest_token.clone()).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "guest: {answer}");
    let seen = look(one.clone(), guest_token).await;
    assert_eq!(seen["community"].get("role_name"), None, "{seen}");
    let (a, b) = tokio::join!(
        take(one.clone(), nia.token.clone()),
        take(one.clone(), sam.token.clone())
    );
    let mut both = [a.0.as_u16(), b.0.as_u16()];
    both.sort();
    assert_eq!(both, [204, 400], "one use, two people");
    assert_eq!(store.invite(&one).await.unwrap().unwrap().uses, 1);

    // Taken away again by hand: the same code gives it back to nobody.
    let holders = store.members_with_role(low).await.unwrap();
    assert_eq!(holders.len(), 1);
    let many = role_invite(&w, &maker.token, &low.to_string(), json!({})).await;
    let other = register_account(store, "other").await;
    assert_eq!(
        take(many.clone(), other.token.clone()).await.0,
        StatusCode::NO_CONTENT
    );
    store.unassign_role(other.id, low).await.unwrap();
    assert_eq!(
        take(many.clone(), other.token.clone()).await.0,
        StatusCode::BAD_REQUEST
    );
    let seen = look(many.clone(), other.token.clone()).await;
    assert_eq!(seen["community"].get("role_name"), None, "{seen}");

    // The maker lost the right.
    store.unassign_role(maker.id, boss).await.unwrap();
    let late = register_account(store, "late").await;
    let seen = look(many.clone(), late.token.clone()).await;
    assert_eq!(seen["community"].get("role_name"), None, "{seen}");
    let (status, answer) = take(many.clone(), late.token.clone()).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{answer}");
    assert_eq!(store.invite(&many).await.unwrap().unwrap().uses, 1);
}

#[tokio::test]
async fn a_manager_does_not_climb_through_an_invite() {
    let w = world(true).await;
    let store = &w.store;
    let mid = store
        .create_role("Mid", Permissions::MANAGE_ROLES, false)
        .await
        .unwrap();
    let top = store
        .create_role("Top", Permissions::BAN_MEMBERS, false)
        .await
        .unwrap();
    let manager = register_account(store, "manager").await;
    store.assign_role(manager.id, mid).await.unwrap();
    let code = role_invite(&w, &w.admin, &top.to_string(), json!({})).await;
    let path = format!("/invites/{code}/role");
    let (status, answer) = call(&w.router, "POST", &path, Some(&manager.token), None).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{answer}");
    assert_eq!(store.invite(&code).await.unwrap().unwrap().uses, 0);
}
