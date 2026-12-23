// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Account and invite writes whose request is dropped after they committed still announce.
//!
//! The retry finds the work done and publishes nothing, so the announcement of the dropped attempt is the only one.

use serde_json::json;
use slimm_server::hub::{Event, Hub};
use slimm_server::permissions::Permissions;
use tower::ServiceExt;

use crate::support;
use support::app::request_authed as request;
use support::dropped::{count_events, drop_after_commit};

#[tokio::test]
async fn a_redeem_dropped_after_it_committed_still_announces_the_role() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-redeem-dropped").await;
    let hub = Hub::new();
    let app = support::app::builder(store.clone())
        .hub(hub.clone())
        .router();
    let admin = store.create_user("root", "Root").await.unwrap();
    store.bootstrap_deployment(admin.id).await.unwrap();
    let joiner = store.create_user("nia", "Nia").await.unwrap();
    let token = store
        .open_session(joiner.id, "dev")
        .await
        .unwrap()
        .access_token;
    let role = store
        .create_role("guest", Permissions::VIEW_CHANNEL, false)
        .await
        .unwrap();
    let code = store
        .create_invite(admin.id, Some(role), None, None)
        .await
        .unwrap()
        .code;
    let mut events = hub.subscribe();

    let redeem = app.clone().oneshot(request(
        "POST",
        &format!("/invites/{code}/redeem"),
        &token,
        None,
    ));
    drop_after_commit(redeem, || {
        let pool = pool.clone();
        async move {
            let uses: i64 = sqlx::query_scalar("SELECT uses FROM invites")
                .fetch_one(&pool)
                .await
                .unwrap();
            uses > 0
        }
    })
    .await;

    let retry = app
        .oneshot(request(
            "POST",
            &format!("/invites/{code}/redeem"),
            &token,
            None,
        ))
        .await
        .unwrap();
    assert!(retry.status().is_success());
    let announced = count_events(&mut events, 1, |event| {
        matches!(event, Event::MemberRoleChanged { user_id, granted: true, .. } if *user_id == joiner.id)
    })
    .await;
    assert_eq!(announced, 1, "a role granted that nobody was told about");
}

#[tokio::test]
async fn an_account_deletion_dropped_after_it_committed_still_announces_the_member_gone() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-delete-account-dropped").await;
    let hub = Hub::new();
    let app = support::app::builder(store.clone())
        .hub(hub.clone())
        .router();
    let admin = store.create_user("root", "Root").await.unwrap();
    store.bootstrap_deployment(admin.id).await.unwrap();
    let admin_token = store
        .open_session(admin.id, "dev")
        .await
        .unwrap()
        .access_token;
    let member = store.create_user("nia", "Nia").await.unwrap();
    let mut events = hub.subscribe();

    let delete = app.clone().oneshot(request(
        "DELETE",
        &format!("/members/{}/account", member.id),
        &admin_token,
        Some(json!({})),
    ));
    drop_after_commit(delete, || {
        let pool = pool.clone();
        async move {
            let closed: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM account_purges")
                .fetch_one(&pool)
                .await
                .unwrap();
            closed > 0
        }
    })
    .await;

    let announced = count_events(&mut events, 1, |event| {
        matches!(event, Event::MemberRemoved { user_id, deleted: true } if *user_id == member.id)
    })
    .await;
    assert_eq!(announced, 1, "a deleted member nobody was told about");
}

#[tokio::test]
async fn a_device_removal_dropped_after_it_committed_still_closes_its_sockets() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-device-dropped").await;
    let hub = Hub::new();
    let app = support::app::builder(store.clone())
        .hub(hub.clone())
        .router();
    let user = store.create_user("nia", "Nia").await.unwrap();
    let lost = store.open_session(user.id, "lost").await.unwrap();
    let token = store
        .open_session(user.id, "kept")
        .await
        .unwrap()
        .access_token;
    let mut events = hub.subscribe();

    let remove = app.clone().oneshot(request(
        "DELETE",
        &format!("/devices/{}", lost.device_id),
        &token,
        None,
    ));
    drop_after_commit(remove, || {
        let pool = pool.clone();
        async move {
            let left: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM devices WHERE name = 'lost'")
                .fetch_one(&pool)
                .await
                .unwrap();
            left == 0
        }
    })
    .await;

    let closed = count_events(
        &mut events,
        1,
        |event| matches!(event, Event::SessionRevoked(id) if *id == lost.session_id),
    )
    .await;
    assert_eq!(closed, 1, "a removed device kept its open socket");
}

#[tokio::test]
async fn a_replayed_refresh_token_dropped_after_it_committed_still_closes_the_session() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-refresh-dropped").await;
    let hub = Hub::new();
    let app = support::app::builder(store.clone())
        .hub(hub.clone())
        .router();
    let user = store.create_user("nia", "Nia").await.unwrap();
    let original = store.open_session(user.id, "phone").await.unwrap();
    let rotated = match store.rotate_refresh(&original.refresh_token).await.unwrap() {
        slimm_server::store::RefreshOutcome::Rotated(tokens) => tokens,
        _ => panic!("first refresh should rotate"),
    };
    store.authenticate(&rotated.access_token).await.unwrap();
    let mut events = hub.subscribe();

    let replay = app.clone().oneshot(support::app::request(
        "POST",
        "/auth/refresh",
        None,
        Some(json!({ "refresh_token": original.refresh_token })),
    ));
    drop_after_commit(replay, || {
        let pool = pool.clone();
        async move {
            let revoked: i64 =
                sqlx::query_scalar("SELECT COUNT(*) FROM sessions WHERE revoked_at IS NOT NULL")
                    .fetch_one(&pool)
                    .await
                    .unwrap();
            revoked > 0
        }
    })
    .await;

    let closed = count_events(
        &mut events,
        1,
        |event| matches!(event, Event::SessionRevoked(id) if *id == original.session_id),
    )
    .await;
    assert_eq!(closed, 1, "a replayed token left its thief's socket open");
}

#[tokio::test]
async fn a_bulk_removal_dropped_after_it_committed_still_closes_every_socket() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-bulk-removal-dropped").await;
    let hub = Hub::new();
    let app = support::app::builder(store.clone())
        .hub(hub.clone())
        .router();
    let admin = store.create_user("root", "Root").await.unwrap();
    store.bootstrap_deployment(admin.id).await.unwrap();
    let token = store
        .open_session(admin.id, "dev")
        .await
        .unwrap()
        .access_token;
    let mut removed = Vec::new();
    for name in ["nia", "omar"] {
        let user = store.create_user(name, name).await.unwrap();
        store.open_session(user.id, "phone").await.unwrap();
        removed.push(user.id);
    }
    let mut events = hub.subscribe();

    let ids: Vec<String> = removed.iter().map(ToString::to_string).collect();
    let removal = app.clone().oneshot(request(
        "POST",
        "/members/bulk-removal",
        &token,
        Some(json!({ "user_ids": ids })),
    ));
    drop_after_commit(removal, || {
        let pool = pool.clone();
        async move {
            let revoked: i64 =
                sqlx::query_scalar("SELECT COUNT(*) FROM sessions WHERE revoked_at IS NOT NULL")
                    .fetch_one(&pool)
                    .await
                    .unwrap();
            revoked > 0
        }
    })
    .await;

    let announced = count_events(&mut events, 4, |event| match event {
        Event::SessionRevoked(_) => true,
        Event::MemberRemoved { user_id, .. } => removed.contains(user_id),
        _ => false,
    })
    .await;
    assert_eq!(announced, 4, "a removed member kept an open socket");
}

#[tokio::test]
async fn a_bulk_timeout_dropped_after_it_committed_is_still_announced() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-bulk-timeout-dropped").await;
    let hub = Hub::new();
    let app = support::app::builder(store.clone())
        .hub(hub.clone())
        .router();
    let admin = store.create_user("root", "Root").await.unwrap();
    store.bootstrap_deployment(admin.id).await.unwrap();
    let token = store
        .open_session(admin.id, "dev")
        .await
        .unwrap()
        .access_token;
    let member = store.create_user("nia", "Nia").await.unwrap().id;
    let mut events = hub.subscribe();

    let timeout = app.clone().oneshot(request(
        "POST",
        "/members/bulk-timeout",
        &token,
        Some(json!({ "user_ids": [member.to_string()], "duration_seconds": 60 })),
    ));
    drop_after_commit(timeout, || {
        let pool = pool.clone();
        async move {
            let logged: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM moderation_audit_log")
                .fetch_one(&pool)
                .await
                .unwrap();
            logged > 0
        }
    })
    .await;

    let announced = count_events(
        &mut events, 1,
        |event| matches!(event, Event::MemberTimeoutChanged { user_id, until: Some(_) } if *user_id == member),
    )
    .await;
    assert_eq!(announced, 1, "a timeout nobody was told about");
}
