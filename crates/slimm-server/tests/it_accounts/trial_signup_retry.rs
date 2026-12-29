// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A guest whose sign-up was stored and whose answer never arrived. They have no password, so
//! the answer held the only way in.

use axum::http::StatusCode;
use serde_json::{Value, json};
use uuid::Uuid;

use super::trial_accounts::{World, world};
use crate::support::app::call;

const KEY: &str = "a-secret-the-app-made-for-this-sign-up-0001";

/// The same request twice, as the app sends it when the button is pressed again.
async fn twice(w: &World, path: &str, body: Value) -> (StatusCode, Value) {
    let (status, first) = call(&w.router, "POST", path, None, Some(body.clone())).await;
    assert_eq!(status, StatusCode::OK, "{first}");
    call(&w.router, "POST", path, None, Some(body)).await
}

#[tokio::test]
async fn a_guest_who_presses_again_gets_into_their_account() {
    let w = world(true).await;
    let single_use = json!({ "allow_trial": true, "max_uses": 1 });
    let admin = Some(w.admin.as_str());
    let (_, invite) = call(&w.router, "POST", "/invites", admin, Some(single_use)).await;
    let guest = json!({
        "invite_code": invite["code"],
        "username": "visitor",
        "device_name": "phone",
        "install_id": Uuid::now_v7(),
        "signup_key": KEY,
    });
    let (status, answer) = twice(&w, "/auth/trial", guest).await;
    assert_eq!(status, StatusCode::OK, "no way into the account: {answer}");
}

#[tokio::test]
async fn somebody_with_a_password_signs_in_after_the_same() {
    let w = world(true).await;
    let person = json!({
        "invite_code": w.invite(false).await,
        "username": "member",
        "password": "correct-horse-battery",
        "device_name": "phone",
    });
    let (status, answer) = twice(&w, "/auth/register", person).await;
    assert_eq!(status, StatusCode::CONFLICT, "{answer}");
    let login = json!({
        "username": "member",
        "password": "correct-horse-battery",
        "device_name": "phone",
    });
    let (status, answer) = call(&w.router, "POST", "/auth/login", None, Some(login)).await;
    assert_eq!(status, StatusCode::OK, "{answer}");
}

/// A name and a code can be seen or guessed, so neither may be enough.
#[tokio::test]
async fn only_the_same_key_name_and_code_pick_the_account_up() {
    let w = world(true).await;
    let code = w.invite(true).await;
    let guest = |name: &str, code: &str, key: Option<&str>| {
        let mut body = json!({ "invite_code": code, "username": name, "device_name": "phone" });
        if let Some(key) = key {
            body["signup_key"] = json!(key);
        }
        body
    };
    let ask = |body: Value| call(&w.router, "POST", "/auth/trial", None, Some(body));
    let (status, made) = ask(guest("visitor", &code, Some(KEY))).await;
    assert_eq!(status, StatusCode::OK, "{made}");
    let second_code = w.invite(true).await;
    let other_key = "another-secret-that-was-never-sent-before-02";

    for refused in [
        guest("visitor", &code, None),
        guest("visitor", &code, Some(other_key)),
        guest("visitor", &second_code, Some(KEY)),
    ] {
        let (status, answer) = ask(refused.clone()).await;
        assert_ne!(status, StatusCode::OK, "{refused} got in: {answer}");
    }
    let (status, other) = ask(guest("someone", &code, Some(KEY))).await;
    assert_eq!(status, StatusCode::OK, "{other}");
    assert_ne!(other["user_id"], made["user_id"]);
    let (status, again) = ask(guest("visitor", &code, Some(KEY))).await;
    assert_eq!(status, StatusCode::OK, "{again}");
    assert_eq!(again["user_id"], made["user_id"]);
}

#[tokio::test]
async fn the_key_dies_with_a_password() {
    let w = world(true).await;
    let code = w.invite(true).await;
    let guest = |name: &str| {
        json!({
            "invite_code": code, "username": name, "device_name": "phone", "signup_key": KEY,
        })
    };
    let ask = |body: Value| call(&w.router, "POST", "/auth/trial", None, Some(body));
    let (status, kept) = ask(guest("kept")).await;
    assert_eq!(status, StatusCode::OK, "{kept}");
    let token = kept["access_token"].as_str().unwrap();
    let password = json!({ "password": "correct-horse-battery" });
    let (status, answer) = call(
        &w.router,
        "POST",
        "/account/keep",
        Some(token),
        Some(password),
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{answer}");
    assert_eq!(ask(guest("kept")).await.0, StatusCode::CONFLICT);
}

#[tokio::test]
async fn the_key_dies_after_a_few_minutes() {
    let (store, pool, _guard) = crate::support::new_store_with_pool("slimm-trial-key-age").await;
    let router = crate::support::app::app(store.clone());
    let owner = crate::support::app::register_account(&store, "root").await;
    let admin = Some(owner.token.as_str());
    let on = json!({ "trial_accounts": true });
    call(&router, "PATCH", "/space/settings", admin, Some(on)).await;
    let trial = json!({ "allow_trial": true });
    let (_, invite) = call(&router, "POST", "/invites", admin, Some(trial)).await;
    let guest = json!({
        "invite_code": invite["code"], "username": "late", "device_name": "phone",
        "signup_key": KEY,
    });
    let ask = || call(&router, "POST", "/auth/trial", None, Some(guest.clone()));
    let (status, made) = ask().await;
    assert_eq!(status, StatusCode::OK, "{made}");
    sqlx::query("UPDATE trial_accounts SET signup_key_expires_at = 0")
        .execute(&pool)
        .await
        .unwrap();
    assert_eq!(ask().await.0, StatusCode::CONFLICT);
}
