// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The AFK move beside what the join itself asks: the Space's plan and the channel's user limit.

use std::time::Instant;

use axum::http::StatusCode;
use slimm_server::hub::Event;
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::store::{AfkAction, AfkSettings, ChannelPatch};
use slimm_server::voice::room_for_channel;
use tower::ServiceExt;

use super::{MINUTE, World, drain, removed_identities, seat, settle, world};
use crate::support;
use support::app::{json_body, request_authed as request};

/// The AFK timeout, a moderator's move and the join itself all ask the plan.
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

/// An AFK channel with `user_limit` and one person in it.
async fn afk_channel(w: &World, user_limit: i64, start: Instant) -> (ChannelId, UserId) {
    let afk = w.store.create_channel("afk", "voice").await.unwrap().id;
    let patch = ChannelPatch {
        user_limit: Some(user_limit),
        ..ChannelPatch::default()
    };
    let limited = w.store.update_channel_settings(afk, patch).await;
    assert!(limited.unwrap().is_some());
    settle(
        w,
        AfkSettings {
            timeout_minutes: 1,
            action: AfkAction::Move,
            channel_id: Some(afk),
        },
    )
    .await;
    let seated = seat(w, afk, start).await;
    (afk, seated)
}

/// A call on a new channel whose `count` people are all silent from `start`.
async fn idle_call(w: &World, name: &str, count: usize, start: Instant) -> ChannelId {
    let channel = w.store.create_channel(name, "voice").await.unwrap().id;
    let mut idle = Vec::new();
    for _ in 0..count {
        idle.push(seat(w, channel, start).await);
    }
    w.recorder.seat_in(&room_for_channel(channel), &idle);
    channel
}

async fn one_place_goes_to_one_of_three(w: &World, user_limit: i64) {
    let start = Instant::now();
    let (afk, seated) = afk_channel(w, user_limit, start).await;
    idle_call(w, "lounge", 3, start).await;
    let mut events = w.hub.subscribe();
    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 2).await;
    let removed = removed_identities(w);
    assert_eq!(removed.len(), 1, "one place was free: {removed:?}");
    let told = drain(&mut events)
        .iter()
        .filter(|event| matches!(event, Event::VoiceMoved { .. }))
        .count();
    assert_eq!(told, 1);

    let moved = UserId(removed[0].parse().unwrap());
    w.recorder.seat_in(&room_for_channel(afk), &[seated, moved]);
    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 3).await;
    assert_eq!(removed_identities(w), removed, "the channel is full now");
}

#[tokio::test]
async fn a_pass_gives_no_more_places_than_the_channel_has() {
    let w = world("slimm-afk-places").await;
    one_place_goes_to_one_of_three(&w, 2).await;
}

#[tokio::test]
async fn a_pass_gives_no_more_places_than_the_plan_has() {
    let mut w = world("slimm-afk-plan-places").await;
    w.voice = w.voice.clone().with_people_max(Some(2));
    one_place_goes_to_one_of_three(&w, 0).await;
}

#[tokio::test]
async fn a_pass_asks_once_who_is_in_each_call() {
    let w = world("slimm-afk-listings").await;
    let start = Instant::now();
    let (afk, _) = afk_channel(&w, 1, start).await;
    let lounge = idle_call(&w, "lounge", 3, start).await;
    let garage = idle_call(&w, "garage", 2, start).await;
    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 2).await;
    assert!(removed_identities(&w).is_empty());
    let mut listed = w.recorder.listed.lock().unwrap().clone();
    let mut calls = [afk, lounge, garage].map(room_for_channel).to_vec();
    listed.sort();
    calls.sort();
    assert_eq!(listed, calls);
}
