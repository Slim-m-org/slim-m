// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A voice channel's notice choice follows the account's other devices, one field at a time.

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::hub::{AccountNotificationScope, Event, Hub};
use slimm_server::permissions::Permissions;

use crate::support;
use support::app::{call_as, register_account};

#[tokio::test]
async fn one_field_is_written_alone_and_the_other_devices_hear_of_it() {
    let (store, _guard) = support::new_store("slimm-voice-notice-devices").await;
    let hub = Hub::new();
    let router = support::app::builder(store.clone())
        .hub(hub.clone())
        .router();
    store
        .create_role("everyone", Permissions::VIEW_CHANNEL, true)
        .await
        .unwrap();
    let ann = register_account(&store, "ann").await;
    let lounge = store.create_channel("lounge", "voice").await.unwrap().id;
    let uri = format!("/voice-notifications/channels/{lounge}");
    let mut events = hub.subscribe();

    let (status, body) = call_as(
        &router,
        "PUT",
        &uri,
        &ann.token,
        Some(json!({ "joins": "every" })),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let (status, body) = call_as(
        &router,
        "PUT",
        &uri,
        &ann.token,
        Some(json!({ "streams": true })),
    )
    .await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(
        (&body["joins"], &body["streams"]),
        (&json!("every"), &json!(true))
    );
    let heard = std::iter::from_fn(|| events.try_recv().ok())
        .filter(|event| {
            matches!(event, Event::AccountNotificationsChanged { user_id, scope }
                if *user_id == ann.id && *scope == AccountNotificationScope::Voice)
        })
        .count();
    assert_eq!(heard, 2);
}
