// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A two-factor secret the running data key did not seal, as after a start that
//! `SLIMM_DATA_KEY_ALLOW_NEW` let through: the member is told why rather than
//! answered 500, and a recovery code, which never needed the key, still works.
#![allow(dead_code)]

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::data_key::DataKey;
use slimm_server::totp;
use tower::ServiceExt;

use crate::support;
use crate::totp_support;
use totp_support::{
    PASSWORD, app, begin_enrolment, enrol_and_confirm, json_body, login_for_challenge, member,
    new_store, now_ms, request, verify,
};

/// A member enrolled under one key, and the same database served under another.
struct Rekeyed {
    elsewhere: Router,
    token: String,
    secret: String,
    recovery_codes: Vec<String>,
    _guard: support::TestDbGuard,
}

async fn rekeyed(prefix: &str) -> Rekeyed {
    let (store, auth, guard) = new_store(prefix).await;
    let (token, _) = member(&store, &auth, "ada").await;
    let (secret, recovery_codes) =
        enrol_and_confirm(&app(store.clone(), auth.clone()), &token).await;
    Rekeyed {
        elsewhere: app(store.with_data_key(DataKey::ephemeral()), auth),
        token,
        secret,
        recovery_codes,
        _guard: guard,
    }
}

fn current_code(secret: &str) -> String {
    totp::code_at(secret, now_ms()).unwrap()
}

async fn refusal(response: axum::response::Response) -> Value {
    assert_eq!(response.status(), StatusCode::CONFLICT);
    let body = json_body(response).await;
    assert_eq!(body["code"], json!("totp_unreadable"), "{body}");
    body
}

#[tokio::test]
async fn a_sign_in_the_key_cannot_check_says_why_and_takes_a_recovery_code() {
    let r = rekeyed("slimm-totp-unreadable-sign-in").await;
    let challenge = login_for_challenge(&r.elsewhere, "ada").await;

    let refused = refusal(verify(&r.elsewhere, &challenge, &current_code(&r.secret)).await).await;
    let reason = refused["error"].as_str().unwrap();
    assert!(
        reason.contains("recovery code") && reason.contains("administrator"),
        "{reason}"
    );

    let signed_in = verify(&r.elsewhere, &challenge, &r.recovery_codes[0]).await;
    assert_eq!(signed_in.status(), StatusCode::OK);
    assert!(json_body(signed_in).await["access_token"].is_string());
}

/// The server cannot tell a right code from a guess here, so each still counts
/// against the lockout and a recovery code cannot be ground through this path.
#[tokio::test]
async fn codes_the_key_cannot_check_still_count_towards_the_lockout() {
    let r = rekeyed("slimm-totp-unreadable-lockout").await;
    let challenge = login_for_challenge(&r.elsewhere, "ada").await;
    for _ in 0..totp::MAX_FAILURES {
        refusal(verify(&r.elsewhere, &challenge, "000000").await).await;
    }
    let locked = verify(&r.elsewhere, &challenge, &r.recovery_codes[0]).await;
    assert_eq!(locked.status(), StatusCode::TOO_MANY_REQUESTS);
}

#[tokio::test]
async fn turning_off_a_factor_the_key_cannot_check_takes_a_recovery_code() {
    let r = rekeyed("slimm-totp-unreadable-disable").await;
    let disable = |code: String| {
        r.elsewhere.clone().oneshot(request(
            "POST",
            "/auth/totp/disable",
            Some(&r.token),
            Some(json!({ "code": code })),
        ))
    };

    refusal(disable(current_code(&r.secret)).await.unwrap()).await;
    let off = disable(r.recovery_codes[0].clone()).await.unwrap();
    assert_eq!(off.status(), StatusCode::NO_CONTENT);
}

#[tokio::test]
async fn a_setup_the_key_cannot_finish_says_to_start_again() {
    let (store, auth, _guard) = new_store("slimm-totp-unreadable-setup").await;
    let (token, _) = member(&store, &auth, "ada").await;
    let secret = begin_enrolment(&app(store.clone(), auth.clone()), &token).await;
    let elsewhere = app(store.with_data_key(DataKey::ephemeral()), auth);

    let confirm = request(
        "POST",
        "/auth/totp/confirm",
        Some(&token),
        Some(json!({ "code": current_code(&secret), "password": PASSWORD })),
    );
    let refused = refusal(elsewhere.oneshot(confirm).await.unwrap()).await;
    let reason = refused["error"].as_str().unwrap();
    assert!(reason.contains("Start it again"), "{reason}");
}
