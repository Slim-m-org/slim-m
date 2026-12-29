// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Trial accounts: a username and a session, gated by a space setting and an invite flag,
//! restricted server-side, kept or swept.

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::http::trial_accounts::run_sweep_pass;
use slimm_server::state::AppState;
use slimm_server::store::{Store, TRIAL_IDLE_MS};
use tower::ServiceExt;

use crate::support;
use support::app::{builder, call, json_body, request};
use support::overwrite_harness::{new_store, register};

pub(super) const DAY_MS: i64 = 24 * 60 * 60 * 1000;

pub(super) fn now_ms() -> i64 {
    let since_epoch = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap();
    i64::try_from(since_epoch.as_millis()).unwrap()
}

pub(super) struct World {
    pub(super) store: Store,
    pub(super) state: AppState,
    pub(super) router: Router,
    pub(super) admin: String,
    pub(super) admin_id: String,
    _guard: support::TestDbGuard,
}

pub(super) async fn world(setting: bool) -> World {
    let (store, guard) = new_store("slimm-trial").await;
    let (admin, admin_id) = register(&store, "root").await;
    let state = builder(store.clone()).build();
    let router = slimm_server::http::router(state.clone());
    let w = World {
        store,
        state,
        router,
        admin,
        admin_id,
        _guard: guard,
    };
    if setting {
        w.set_setting(true).await;
    }
    w
}

impl World {
    pub(super) async fn set_setting(&self, on: bool) {
        let (status, body) = call(
            &self.router,
            "PATCH",
            "/space/settings",
            Some(&self.admin),
            Some(json!({"trial_accounts": on})),
        )
        .await;
        assert_eq!(status, StatusCode::OK, "{body}");
        assert_eq!(body["trial_accounts"], on);
    }

    pub(super) async fn invite(&self, allow_trial: bool) -> String {
        let (status, invite) = call(
            &self.router,
            "POST",
            "/invites",
            Some(&self.admin),
            Some(json!({"allow_trial": allow_trial})),
        )
        .await;
        assert_eq!(status, StatusCode::OK, "{invite}");
        assert_eq!(invite["allow_trial"], allow_trial);
        invite["code"].as_str().unwrap().to_owned()
    }

    pub(super) async fn signup(&self, code: &str, name: &str) -> (StatusCode, Value) {
        call(
            &self.router,
            "POST",
            "/auth/trial",
            None,
            Some(json!({"invite_code": code, "username": name, "device_name": "browser"})),
        )
        .await
    }

    pub(super) async fn trial(&self, name: &str) -> (String, String) {
        let code = self.invite(true).await;
        let (status, body) = self.signup(&code, name).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        (
            body["access_token"].as_str().unwrap().to_owned(),
            body["user_id"].as_str().unwrap().to_owned(),
        )
    }
}

#[tokio::test]
async fn signup_is_refused_while_the_space_setting_is_off() {
    let w = world(false).await;
    let code = w.invite(true).await;
    let (status, body) = w.signup(&code, "visitor").await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
    assert!(
        w.store
            .live_user_id_by_username("visitor")
            .await
            .unwrap()
            .is_none()
    );
}

#[tokio::test]
async fn signup_is_refused_when_the_invite_does_not_allow_trials() {
    let w = world(true).await;
    let code = w.invite(false).await;
    let (status, body) = w.signup(&code, "visitor").await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    assert!(
        w.store
            .live_user_id_by_username("visitor")
            .await
            .unwrap()
            .is_none()
    );
    let (status, _) = w.signup("nosuchcode", "visitor").await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn signup_returns_a_session_and_marks_the_account() {
    let w = world(true).await;
    let (token, id) = w.trial("visitor").await;

    let (status, me) = call(&w.router, "GET", "/me", Some(&token), None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(me["trial"], true);
    assert_eq!(me["id"], id);

    let (_, members) = call(&w.router, "GET", "/members", Some(&w.admin), None).await;
    let listed = members
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["id"] == id)
        .expect("a trial account is listed as a member");
    assert_eq!(listed["trial"], true);
    let admin = members
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["id"] == w.admin_id.as_str());
    assert!(admin.unwrap().get("trial").is_none());

    let (_, version) = call(&w.router, "GET", "/version", None, None).await;
    assert_eq!(version["trial_accounts"], true);
}

#[tokio::test]
async fn a_trial_invite_spends_a_use_and_cannot_be_replayed_by_name() {
    let w = world(true).await;
    let (status, invite) = call(
        &w.router,
        "POST",
        "/invites",
        Some(&w.admin),
        Some(json!({"allow_trial": true, "max_uses": 1})),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let code = invite["code"].as_str().unwrap();
    assert_eq!(w.signup(code, "first").await.0, StatusCode::OK);
    assert_eq!(w.signup(code, "second").await.0, StatusCode::BAD_REQUEST);
    assert!(
        w.store
            .live_user_id_by_username("second")
            .await
            .unwrap()
            .is_none()
    );

    let code = w.invite(true).await;
    assert_eq!(w.signup(&code, "first").await.0, StatusCode::CONFLICT);
}

#[tokio::test]
async fn a_web_client_gets_its_refresh_token_in_a_cookie() {
    let w = world(true).await;
    let code = w.invite(true).await;
    let mut req = request(
        "POST",
        "/auth/trial",
        None,
        Some(json!({"invite_code": code, "username": "webby", "device_name": "browser"})),
    );
    req.headers_mut()
        .insert("x-slimm-web-session", "cookie".parse().unwrap());
    let response = w.router.clone().oneshot(req).await.unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    let cookie = response
        .headers()
        .get("set-cookie")
        .unwrap()
        .to_str()
        .unwrap()
        .to_owned();
    assert!(
        cookie.contains("HttpOnly") && cookie.contains("__Host-slimm_rt_"),
        "{cookie}"
    );
    let body = json_body(response).await;
    assert!(body.get("refresh_token").is_none());
}

#[tokio::test]
async fn keep_sets_a_password_and_clears_the_trial() {
    let w = world(true).await;
    let (token, _) = w.trial("visitor").await;
    let (status, _) = call(
        &w.router,
        "POST",
        "/account/keep",
        Some(&token),
        Some(json!({"password": "short"})),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);

    let (status, body) = call(
        &w.router,
        "POST",
        "/account/keep",
        Some(&token),
        Some(json!({"password": "a-long-enough-password"})),
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");

    let (_, me) = call(&w.router, "GET", "/me", Some(&token), None).await;
    assert!(me.get("trial").is_none());
    let (status, signed_in) = call(
        &w.router,
        "POST",
        "/auth/login",
        None,
        Some(json!({"username": "visitor", "password": "a-long-enough-password", "device_name": "laptop"})),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{signed_in}");

    let (status, _) = call(
        &w.router,
        "POST",
        "/account/keep",
        Some(&token),
        Some(json!({"password": "a-long-enough-password"})),
    )
    .await;
    assert_eq!(status, StatusCode::CONFLICT, "no longer a trial");
    let (status, _) = call(
        &w.router,
        "POST",
        "/account/keep",
        Some(&w.admin),
        Some(json!({"password": "a-long-enough-password"})),
    )
    .await;
    assert_eq!(
        status,
        StatusCode::CONFLICT,
        "a normal account has nothing to keep"
    );

    // A kept account is no longer swept.
    let removed = run_sweep_pass(&w.state, now_ms() + 30 * DAY_MS).await;
    assert_eq!(removed, 0);
}

#[tokio::test]
async fn a_trial_account_has_no_password_to_sign_in_with() {
    let w = world(true).await;
    w.trial("visitor").await;
    let (status, _) = call(
        &w.router,
        "POST",
        "/auth/login",
        None,
        Some(json!({"username": "visitor", "password": "", "device_name": "x"})),
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn the_sweep_deletes_only_trials_idle_for_more_than_a_week() {
    let w = world(true).await;
    let (_, idle) = w.trial("idle").await;
    let (_, active) = w.trial("active").await;
    let start = now_ms();
    let active_id = active.parse().map(slimm_server::ids::UserId).unwrap();
    // The active one is seen three days in; the other never is.
    w.store
        .touch_trial_account(active_id, start + 3 * DAY_MS)
        .await
        .unwrap();

    let day_six = run_sweep_pass(&w.state, start + 6 * DAY_MS).await;
    assert_eq!(day_six, 0, "nothing is a week idle yet");

    let day_eight = run_sweep_pass(&w.state, start + 8 * DAY_MS).await;
    assert_eq!(day_eight, 1);
    assert!(
        w.store
            .live_user_id_by_username("idle")
            .await
            .unwrap()
            .is_none()
    );
    assert!(
        w.store
            .live_user_id_by_username("active")
            .await
            .unwrap()
            .is_some()
    );
    assert!(
        w.store
            .live_user_id_by_username("root")
            .await
            .unwrap()
            .is_some()
    );
    let _ = idle;

    let day_eleven = run_sweep_pass(&w.state, start + 3 * DAY_MS + TRIAL_IDLE_MS + DAY_MS).await;
    assert_eq!(day_eleven, 1);
    assert!(
        w.store
            .live_user_id_by_username("active")
            .await
            .unwrap()
            .is_none()
    );
    assert!(
        w.store
            .live_user_id_by_username("root")
            .await
            .unwrap()
            .is_some()
    );
}

#[tokio::test]
async fn a_visit_is_recorded_at_most_once_an_hour() {
    let w = world(true).await;
    let (_, id) = w.trial("visitor").await;
    let id = id.parse().map(slimm_server::ids::UserId).unwrap();
    let start = now_ms();
    let step = slimm_server::store::TRIAL_SEEN_STEP_MS;

    w.store
        .touch_trial_account(id, start + step * 2)
        .await
        .unwrap();
    // A second touch inside the hour changes nothing, so a week is counted from the first.
    w.store
        .touch_trial_account(id, start + step * 2 + step / 2)
        .await
        .unwrap();
    let idle = w
        .store
        .idle_trial_accounts(start + step * 2 + TRIAL_IDLE_MS + 1)
        .await
        .unwrap();
    assert_eq!(idle, vec![id]);
    let idle = w
        .store
        .idle_trial_accounts(start + step * 2 + TRIAL_IDLE_MS)
        .await
        .unwrap();
    assert!(idle.is_empty());
}

#[tokio::test]
async fn a_space_holds_a_bounded_number_of_trial_accounts() {
    let w = world(true).await;
    let code = w.invite(true).await;
    for n in 0..slimm_server::store::MAX_LIVE_TRIAL_ACCOUNTS {
        let name = format!("t{n}");
        w.store
            .register_trial_account(&name, &name, &code, &Default::default(), None)
            .await
            .unwrap_or_else(|_| panic!("trial {n} fits"));
    }
    let (status, body) = w.signup(&code, "one-too-many").await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
}

/// A guest has no password to confirm a data download with, so the refusal says what to do.
#[tokio::test]
async fn a_guest_asking_for_their_data_is_told_to_set_a_password() {
    let w = world(true).await;
    let (token, _) = w.trial("visitor").await;
    let (status, answer) = call(&w.router, "POST", "/exports/member", Some(&token), None).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{answer}");
    assert_eq!(
        answer["error"],
        "set a password first, then ask for your data"
    );
}
