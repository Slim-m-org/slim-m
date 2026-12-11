// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a trial account may not do, enforced server-side.

use axum::http::StatusCode;
use serde_json::json;

use super::trial_accounts::world;
use crate::support::app::call;

#[tokio::test]
async fn a_trial_account_cannot_create_invites() {
    let w = world(true).await;
    let (token, _) = w.trial("visitor").await;
    let (status, _) = call(&w.router, "POST", "/invites", Some(&token), Some(json!({}))).await;
    assert_eq!(status, StatusCode::FORBIDDEN);

    // Even when every member may invite.
    let (status, _) = call(
        &w.router,
        "PATCH",
        "/space/settings",
        Some(&w.admin),
        Some(json!({"members_can_invite": true})),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let (status, _) = call(&w.router, "POST", "/invites", Some(&token), Some(json!({}))).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn a_trial_account_cannot_hold_admin_or_manage_roles() {
    let w = world(true).await;
    let (_, id) = w.trial("visitor").await;
    let (status, risky) = call(
        &w.router,
        "POST",
        "/roles",
        Some(&w.admin),
        Some(json!({"name": "mods", "permissions": 8})),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{risky}");
    let (status, plain) = call(
        &w.router,
        "POST",
        "/roles",
        Some(&w.admin),
        Some(json!({"name": "regulars", "permissions": 0})),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{plain}");

    let risky_id = risky["id"].as_str().unwrap();
    let plain_id = plain["id"].as_str().unwrap();
    let put = |role: &str| format!("/members/{id}/roles/{role}");
    let (status, _) = call(&w.router, "PUT", &put(risky_id), Some(&w.admin), None).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let (status, _) = call(&w.router, "PUT", &put(plain_id), Some(&w.admin), None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);

    let (status, _) = call(
        &w.router,
        "PATCH",
        &format!("/roles/{plain_id}"),
        Some(&w.admin),
        Some(json!({"permissions": 1})),
    )
    .await;
    assert_eq!(
        status,
        StatusCode::FORBIDDEN,
        "a held role cannot grow admin"
    );
}

#[tokio::test]
async fn a_trial_account_can_only_reply_to_a_direct_message() {
    let w = world(true).await;
    let (token, trial_id) = w.trial("visitor").await;

    let (status, _) = call(
        &w.router,
        "POST",
        &format!("/dms/{}", w.admin_id),
        Some(&token),
        None,
    )
    .await;
    assert_eq!(
        status,
        StatusCode::FORBIDDEN,
        "no new DM before being messaged"
    );

    // An admin opens the DM and writes first.
    let (status, dm) = call(
        &w.router,
        "POST",
        &format!("/dms/{trial_id}"),
        Some(&w.admin),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{dm}");
    let channel = dm["channel_id"].as_str().unwrap();
    let (status, _) = call(
        &w.router,
        "POST",
        &format!("/dms/{}", w.admin_id),
        Some(&token),
        None,
    )
    .await;
    assert_eq!(
        status,
        StatusCode::FORBIDDEN,
        "an empty DM is not a message"
    );

    let (status, body) = call(
        &w.router,
        "POST",
        &format!("/channels/{channel}/messages"),
        Some(&w.admin),
        Some(json!({"id": uuid::Uuid::now_v7().to_string(), "content": "welcome"})),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let (status, _) = call(
        &w.router,
        "POST",
        &format!("/dms/{}", w.admin_id),
        Some(&token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn a_trial_account_gets_no_push_and_a_lower_upload_cap() {
    let w = world(true).await;
    let (token, _) = w.trial("visitor").await;
    let (status, _) = call(
        &w.router,
        "PUT",
        "/push",
        Some(&token),
        Some(json!({
            "platform": "android",
            "push_token": "token",
            "push_public_key": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
        })),
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN);

    let nine_mib = 9 * 1024 * 1024;
    let upload = json!({"filename": "big.bin", "size": nine_mib});
    let (status, _) = call(
        &w.router,
        "POST",
        "/attachments/uploads",
        Some(&token),
        Some(upload.clone()),
    )
    .await;
    assert_eq!(status, StatusCode::PAYLOAD_TOO_LARGE);
    let (status, body) = call(
        &w.router,
        "POST",
        "/attachments/uploads",
        Some(&w.admin),
        Some(upload),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED, "{body}");
}
