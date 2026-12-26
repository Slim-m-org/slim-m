// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A refused refresh says why, so a client gives a sign-in up only when it really is over (decision 0162).

use axum::Router;
use axum::body::Body;
use axum::http::header::{COOKIE, SET_COOKIE};
use axum::http::{HeaderMap, Request, StatusCode};
use serde_json::{Value, json};
use slimm_server::ids::UserId;
use slimm_server::store::Store;
use sqlx::SqlitePool;
use tower::ServiceExt;

use crate::support;

async fn app(prefix: &str) -> (Router, Store, SqlitePool, support::TestDbGuard) {
    let (store, pool, guard) = support::new_store_with_pool(prefix).await;
    let app = support::app::builder(store.clone()).router();
    (app, store, pool, guard)
}

async fn owner(store: &Store) -> UserId {
    store.create_user("ada", "Ada").await.unwrap().id
}

fn refresh(token: &str) -> Request<Body> {
    let body = json!({ "refresh_token": token }).to_string();
    Request::post("/auth/refresh")
        .header("content-type", "application/json")
        .body(Body::from(body))
        .unwrap()
}

fn cookie_refresh(user_id: &str, token: Option<&str>) -> Request<Body> {
    let mut request = Request::post("/auth/refresh")
        .header("content-type", "application/json")
        .header("x-slimm-web-session", "cookie")
        .header("x-slimm-account", user_id);
    if let Some(token) = token {
        request = request.header(COOKIE, format!("__Host-slimm_rt_{user_id}={token}"));
    }
    request.body(Body::from("{}")).unwrap()
}

async fn send(app: &Router, request: Request<Body>) -> (StatusCode, HeaderMap, Value) {
    let response = app.clone().oneshot(request).await.unwrap();
    let (status, headers) = (response.status(), response.headers().clone());
    let body = support::app::json_body_or_null(response).await;
    (status, headers, body)
}

async fn refusal(app: &Router, request: Request<Body>) -> (Value, bool) {
    let (status, headers, body) = send(app, request).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(body["error"], "invalid credentials");
    (body["code"].clone(), headers.contains_key(SET_COOKIE))
}

async fn expire_all(pool: &SqlitePool) {
    sqlx::query("UPDATE refresh_tokens SET expires_at = 1")
        .execute(pool)
        .await
        .unwrap();
}

#[tokio::test]
async fn a_token_this_database_never_issued_is_unknown_and_not_over() {
    let (app, _store, _pool, _guard) = app("slimm-refusal-unknown").await;
    let (code, _) = refusal(&app, refresh("from-another-database")).await;
    assert_eq!(code, "session_unknown");
}

#[tokio::test]
async fn a_revoked_session_says_it_was_signed_out() {
    let (app, store, _pool, _guard) = app("slimm-refusal-revoked").await;
    let user = owner(&store).await;
    let tokens = store.open_session(user, "laptop").await.unwrap();
    store.revoke_session(tokens.session_id).await.unwrap();
    let (code, _) = refusal(&app, refresh(&tokens.refresh_token)).await;
    assert_eq!(code, "session_signed_out");
}

#[tokio::test]
async fn a_removed_device_and_a_lapsed_sign_in_say_so() {
    let (app, store, pool, _guard) = app("slimm-refusal-device").await;
    let user = owner(&store).await;
    let removed = store.open_session(user, "phone").await.unwrap();
    store.remove_device(user, removed.device_id).await.unwrap();
    let (code, _) = refusal(&app, refresh(&removed.refresh_token)).await;
    assert_eq!(code, "session_signed_out");

    let lapsed = store.open_session(user, "tablet").await.unwrap();
    expire_all(&pool).await;
    let (code, _) = refusal(&app, refresh(&lapsed.refresh_token)).await;
    assert_eq!(code, "session_expired");
}

#[tokio::test]
async fn a_replayed_token_is_named_and_still_ends_the_family() {
    let (app, store, _pool, _guard) = app("slimm-refusal-reused").await;
    let user = owner(&store).await;
    let first = store.open_session(user, "laptop").await.unwrap();
    let (status, _, second) = send(&app, refresh(&first.refresh_token)).await;
    assert_eq!(status, StatusCode::OK);
    let access = second["access_token"].as_str().unwrap();
    assert!(store.authenticate(access).await.unwrap().is_some());

    let (code, _) = refusal(&app, refresh(&first.refresh_token)).await;
    assert_eq!(code, "session_reused");
    let newest = second["refresh_token"].as_str().unwrap();
    let (code, _) = refusal(&app, refresh(newest)).await;
    assert_eq!(
        code, "session_signed_out",
        "the leak takes the whole family"
    );
}

#[tokio::test]
async fn a_browser_keeps_a_cookie_that_a_right_database_or_clock_would_accept() {
    let (app, store, pool, _guard) = app("slimm-refusal-cookie").await;
    let user = owner(&store).await;
    let id = user.to_string();

    let (code, cleared) = refusal(&app, cookie_refresh(&id, Some("other-database"))).await;
    assert_eq!((code, cleared), (json!("session_unknown"), false));

    let lapsed = store.open_session(user, "browser").await.unwrap();
    expire_all(&pool).await;
    let (code, cleared) = refusal(&app, cookie_refresh(&id, Some(&lapsed.refresh_token))).await;
    assert_eq!((code, cleared), (json!("session_expired"), false));

    let gone = store.open_session(user, "browser").await.unwrap();
    store.revoke_session(gone.session_id).await.unwrap();
    let (code, cleared) = refusal(&app, cookie_refresh(&id, Some(&gone.refresh_token))).await;
    assert_eq!((code, cleared), (json!("session_signed_out"), true));

    let (code, cleared) = refusal(&app, cookie_refresh(&id, None)).await;
    assert_eq!((code, cleared), (json!("session_cookie_missing"), false));
}
