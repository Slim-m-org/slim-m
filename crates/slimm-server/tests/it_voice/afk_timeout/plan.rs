// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The AFK move beside what the join itself asks: the Space's plan and the channel's user limit.

use std::time::Instant;

use axum::http::StatusCode;
use slimm_server::hub::Event;
use slimm_server::store::{AfkAction, AfkSettings, ChannelPatch};
use tower::ServiceExt;

use super::{MINUTE, drain, removed_identities, seat, settle, world};
use crate::support;
use support::app::{json_body, request_authed as request};

/// A moderator's move and the join itself both ask the plan; this move does not.
#[tokio::test]
async fn nobody_is_moved_into_an_afk_channel_the_plan_calls_full() {
    let mut w = world("slimm-afk-plan").await;
    w.voice = w.voice.clone().with_people_max(Some(1));
    w.router = support::app::builder(w.store.clone())
        .voice(w.voice.clone())
        .router();
    let lounge = w.store.create_channel("lounge", "voice").await.unwrap();
    let afk = w.store.create_channel("afk", "voice").await.unwrap();
    settle(
        &w,
        AfkSettings {
            timeout_minutes: 1,
            action: AfkAction::Move,
            channel_id: Some(afk.id),
        },
    )
    .await;
    let start = Instant::now();
    seat(&w, afk.id, start).await;
    let user = seat(&w, lounge.id, start).await;
    let mut events = w.hub.subscribe();
    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 2).await;
    let was_moved = drain(&mut events)
        .iter()
        .any(|event| matches!(event, Event::VoiceMoved { user_id, .. } if *user_id == user));

    let token = w
        .store
        .open_session(user, "cli")
        .await
        .unwrap()
        .access_token;
    let uri = format!("/channels/{}/voice/token", afk.id);
    let asked = request("POST", &uri, &token, None);
    let answer = w.router.clone().oneshot(asked).await.unwrap();
    let (status, body) = (answer.status(), json_body(answer).await);
    assert_eq!(status, StatusCode::CONFLICT, "{body}");
    assert!(
        !was_moved,
        "told that they were moved, then refused: {body}"
    );
}

/// Out of their call and refused by the next one, they would be in none.
#[tokio::test]
async fn a_silent_member_stays_until_the_afk_channel_has_room() {
    let w = world("slimm-afk-full").await;
    let lounge = w.store.create_channel("lounge", "voice").await.unwrap();
    let afk = w.store.create_channel("afk", "voice").await.unwrap();
    let limit = |user_limit| ChannelPatch {
        user_limit: Some(user_limit),
        ..ChannelPatch::default()
    };
    let limited = w.store.update_channel_settings(afk.id, limit(1)).await;
    assert!(limited.unwrap().is_some());
    settle(
        &w,
        AfkSettings {
            timeout_minutes: 1,
            action: AfkAction::Move,
            channel_id: Some(afk.id),
        },
    )
    .await;
    let start = Instant::now();
    seat(&w, afk.id, start).await;
    let user = seat(&w, lounge.id, start).await;
    let mut events = w.hub.subscribe();
    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 2).await;
    assert!(removed_identities(&w).is_empty(), "put out of their call");
    assert!(drain(&mut events).is_empty());

    let limited = w.store.update_channel_settings(afk.id, limit(2)).await;
    assert!(limited.unwrap().is_some());
    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 3).await;
    assert_eq!(removed_identities(&w), vec![user.to_string()]);
    let moved =
        |event: &Event| matches!(event, Event::VoiceMoved { user_id, .. } if *user_id == user);
    assert!(drain(&mut events).iter().any(moved));
}
