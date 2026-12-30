// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Holes a trial account must not slip through: grants that bypass role assignment, a sweep that
//! races a keep, a reset code, and the live-trial cap.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::http::trial_accounts::run_sweep_pass;
use slimm_server::ids::UserId;

use super::trial_accounts::{DAY_MS, now_ms, world};
use crate::support::app::{call, general_channel_id};
use crate::support::overwrite_harness::register;

const MANAGE_MESSAGES: i64 = 1 << 3;
const SEND_AND_VIEW: i64 = (1 << 1) | (1 << 2);

async fn everyone_id(w: &super::trial_accounts::World) -> String {
    let (_, roles) = call(&w.router, "GET", "/roles", Some(&w.admin), None).await;
    let found = roles
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["is_everyone"] == true);
    found.unwrap()["id"].as_str().unwrap().to_owned()
}

async fn author_message(w: &super::trial_accounts::World, channel: &str) -> String {
    let (status, sent): (_, Value) = call(
        &w.router,
        "POST",
        &format!("/channels/{channel}/messages"),
        Some(&w.admin),
        Some(json!({"id": uuid::Uuid::now_v7().to_string(), "content": "keep"})),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{sent}");
    sent["id"].as_str().unwrap().to_owned()
}

async fn delete_as(
    w: &super::trial_accounts::World,
    token: &str,
    channel: &str,
    id: &str,
) -> StatusCode {
    call(
        &w.router,
        "DELETE",
        &format!("/channels/{channel}/messages/{id}"),
        Some(token),
        None,
    )
    .await
    .0
}

#[tokio::test]
async fn everyone_and_overwrite_grants_never_reach_a_trial_account() {
    let w = world(true).await;
    let (trial, trial_id) = w.trial("visitor").await;
    let (member, member_id) = register(&w.store, "nia").await;
    let channel = general_channel_id(&w.store).await;
    let everyone = everyone_id(&w).await;

    let grant = json!({"permissions": SEND_AND_VIEW | MANAGE_MESSAGES});
    let (status, body) = call(
        &w.router,
        "PATCH",
        &format!("/roles/{everyone}"),
        Some(&w.admin),
        Some(grant),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    for id in [&trial_id, &member_id] {
        let overwrite = json!({"allow": MANAGE_MESSAGES, "deny": 0});
        let uri = format!("/channels/{channel}/overwrites/member/{id}");
        let (status, body) = call(&w.router, "PUT", &uri, Some(&w.admin), Some(overwrite)).await;
        assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
    }

    let first = author_message(&w, &channel).await;
    assert_eq!(
        delete_as(&w, &trial, &channel, &first).await,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        delete_as(&w, &member, &channel, &first).await,
        StatusCode::NO_CONTENT
    );
}

#[tokio::test]
async fn a_sweep_skips_a_trial_kept_after_the_idle_snapshot() {
    let w = world(true).await;
    let (token, id) = w.trial("visitor").await;
    let id = UserId(id.parse().unwrap());
    let later = now_ms() + 8 * DAY_MS;
    assert_eq!(w.store.idle_trial_accounts(later).await.unwrap(), vec![id]);

    let (status, _) = call(
        &w.router,
        "POST",
        "/account/keep",
        Some(&token),
        Some(json!({"password": "a-long-enough-password"})),
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert!(
        w.store
            .close_idle_trial_account(id, later)
            .await
            .unwrap()
            .is_none()
    );
    assert!(
        w.store
            .live_user_id_by_username("visitor")
            .await
            .unwrap()
            .is_some()
    );

    let (_, again) = w.trial("second").await;
    let again = UserId(again.parse().unwrap());
    w.store
        .touch_trial_account(again, later - DAY_MS)
        .await
        .unwrap();
    assert!(
        w.store
            .close_idle_trial_account(again, later)
            .await
            .unwrap()
            .is_none()
    );
    assert_eq!(run_sweep_pass(&w.state, later).await, 0);
}

#[tokio::test]
async fn a_reset_code_makes_a_trial_a_full_account() {
    let w = world(true).await;
    let (_, id) = w.trial("visitor").await;
    let id = UserId(id.parse().unwrap());
    let admin = UserId(w.admin_id.parse().unwrap());
    let (code, _) = w.store.issue_reset_code(admin, id).await.unwrap();
    w.store
        .consume_reset_code(&code, "not-a-real-hash")
        .await
        .unwrap();
    assert!(!w.store.is_trial_account(id).await.unwrap());
    assert_eq!(run_sweep_pass(&w.state, now_ms() + 30 * DAY_MS).await, 0);
}

#[tokio::test]
async fn a_removed_trial_stops_counting_toward_the_cap() {
    let w = world(true).await;
    let code = w.invite(true).await;
    let mut first = None;
    for n in 0..slimm_server::store::MAX_LIVE_TRIAL_ACCOUNTS {
        let name = format!("t{n}");
        let account = w
            .store
            .register_trial_account(&name, &name, &code, &Default::default(), None)
            .await
            .unwrap();
        first.get_or_insert(account.id);
    }
    assert_eq!(w.signup(&code, "extra").await.0, StatusCode::FORBIDDEN);
    let admin = UserId(w.admin_id.parse().unwrap());
    w.store
        .remove_from_space(first.unwrap(), admin, None)
        .await
        .unwrap();
    assert_eq!(w.signup(&code, "extra").await.0, StatusCode::OK);
}
