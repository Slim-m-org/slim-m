// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET /members/{user_id}/hidden-channels`: only a member's own denial of View, and only to somebody who could lift it.

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode};
use slimm_server::config::Config;
use slimm_server::db;
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::Store;
use tower::ServiceExt;

use crate::support;
use support::app::{app, json_body, register_id_token as register};

async fn new_store() -> (Store, support::TestDbGuard) {
    let (path, guard) = support::TestDbGuard::new("slimm-hidden-channels");
    let config = Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..Config::default()
    };
    let pool = db::connect(&config).await.expect("connect + migrate");
    (Store::new(pool), guard)
}

async fn hidden(app: &Router, member: UserId, token: &str) -> Vec<String> {
    let request = Request::builder()
        .uri(format!("/members/{member}/hidden-channels"))
        .header("authorization", format!("Bearer {token}"))
        .body(Body::empty())
        .unwrap();
    let response = app.clone().oneshot(request).await.unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    let body = json_body(response).await;
    let ids = body["channel_ids"].as_array().unwrap();
    ids.iter()
        .map(|id| id.as_str().unwrap().to_string())
        .collect()
}

async fn deny(store: &Store, channel: ChannelId, member: UserId, bits: Permissions) {
    store
        .set_member_overwrite(channel, member, Permissions::NONE, bits)
        .await
        .unwrap();
}

#[tokio::test]
async fn lists_view_denials_to_whoever_manages_that_channel_only() {
    let (store, _guard) = new_store().await;
    let app = app(store.clone());
    let (_admin, admin_token) = register(&store, "alice").await;
    let (member, member_token) = register(&store, "bob").await;
    let (keeper, keeper_token) = register(&store, "carol").await;

    let shut = store.create_channel("shut", "voice").await.unwrap().id;
    let kept = store.create_channel("kept", "text").await.unwrap().id;
    let muted = store.create_channel("muted", "text").await.unwrap().id;
    deny(&store, shut, member, Permissions::VIEW_CHANNEL).await;
    deny(&store, kept, member, Permissions::VIEW_CHANNEL).await;
    deny(&store, muted, member, Permissions::SEND_MESSAGES).await;
    store
        .set_member_overwrite(kept, keeper, Permissions::MANAGE_ROLES, Permissions::NONE)
        .await
        .unwrap();

    let mut all = hidden(&app, member, &admin_token).await;
    all.sort();
    let mut expected = vec![shut.to_string(), kept.to_string()];
    expected.sort();
    assert_eq!(all, expected, "a denial of anything but View is not listed");
    assert_eq!(
        hidden(&app, member, &keeper_token).await,
        vec![kept.to_string()]
    );
    assert!(hidden(&app, member, &member_token).await.is_empty());

    // Manage Roles from a role's overwrite alone, which no base grant shows.
    let (helper, helper_token) = register(&store, "dan").await;
    let role = store
        .create_role("helpers", Permissions::NONE, false)
        .await
        .unwrap();
    store.assign_role(helper, role).await.unwrap();
    store
        .set_role_overwrite(shut, role, Permissions::MANAGE_ROLES, Permissions::NONE)
        .await
        .unwrap();
    assert_eq!(
        hidden(&app, member, &helper_token).await,
        vec![shut.to_string()]
    );
}
