// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The server taking the last member off an answered DM call ends it, with no LiveKit webhook to say so.
//!
//! Each removal forgets the member's heartbeat, so their own hangup afterwards has nothing to end,
//! and tells the channel at once.

use std::time::Instant;

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::hub::Event;
use slimm_server::ids::ChannelId;
use slimm_server::sweep_stale_call_rings_at;
use slimm_server::voice::RING_TIMEOUT;
use tokio::sync::broadcast::Receiver;
use tower::ServiceExt;
use uuid::Uuid;

use super::call_lengths::{Answered, TALK};
use super::call_records::{harness_with_sfu, ring};
use crate::support;
use support::app::{json_body, register_token_id, request};
use support::fake_sfu::{RecordingRoomService, spawn_sfu};

async fn answered() -> Answered {
    let sfu = spawn_sfu(RecordingRoomService::default()).await;
    let call = Answered::on(harness_with_sfu(&sfu).await).await;
    tokio::time::sleep(TALK).await;
    call
}

async fn send(call: &Answered, method: &str, uri: &str, who: &str, body: Option<Value>) -> Value {
    let response = call
        .h
        .app
        .clone()
        .oneshot(request(method, uri, Some(who), body))
        .await
        .unwrap();
    let status = response.status();
    assert!(status.is_success(), "{method} {uri}: {status}");
    if status == StatusCode::NO_CONTENT {
        return Value::Null;
    }
    json_body(response).await
}

/// Ben hung up on the answered call and Ava, still on it, rings him again.
async fn redialled() -> Answered {
    let call = answered().await;
    call.leaves(&call.ben).await;
    let rang = ring(&call.h.app, &call.channel, &call.ava).await;
    assert_eq!(rang, StatusCode::OK);
    assert_eq!(call.lengths().await, [None], "Ava is still on the call");
    call
}

fn assert_told(mut news: Receiver<Event>, channel: ChannelId) {
    let heard = std::iter::from_fn(|| news.try_recv().ok()).any(|event| {
        let event = match &event {
            Event::Stamped { event, .. } => event,
            other => other,
        };
        matches!(event, Event::VoiceActivityChanged { channel_id } if *channel_id == channel)
    });
    assert!(
        heard,
        "the channel was not told that somebody is off the call"
    );
}

fn assert_ended(lengths: &[Option<i64>]) {
    assert!(lengths[0].is_some_and(|ms| ms >= 60), "{lengths:?}");
}

#[tokio::test]
async fn a_declined_redial_ends_the_call_the_caller_was_still_on() {
    let call = redialled().await;
    let uri = format!("/channels/{}/voice/ring/decline", call.channel);
    let news = call.h.hub.subscribe();
    send(&call, "POST", &uri, &call.ben, None).await;
    assert_told(news, call.channel_id());

    let lengths = call.lengths().await;
    assert_ended(&lengths);
    assert_eq!(lengths[1..], [None], "nobody was on the declined one");
}

#[tokio::test]
async fn a_redial_nobody_answers_ends_the_call_the_caller_was_still_on() {
    let call = redialled().await;
    let (voice, hub, store) = (&call.h.voice, &call.h.hub, &call.h.store);
    let late = Instant::now() + RING_TIMEOUT;
    // Ava keeps beating while it rings.
    voice.record_heartbeat_at_for_test(call.ava_id, call.channel_id(), late);
    let news = call.h.hub.subscribe();
    sweep_stale_call_rings_at(voice, hub, store, &call.h.state.push, late).await;
    assert_told(news, call.channel_id());

    let lengths = call.lengths().await;
    assert_ended(&lengths);
    assert_eq!(lengths[1..], [None], "nobody answered the second one");
}

#[tokio::test]
async fn blocking_the_last_member_on_a_call_ends_it() {
    let call = answered().await;
    call.leaves(&call.ava).await;
    assert_eq!(call.lengths().await, [None], "Ben is still on the call");

    let uri = format!("/blocks/{}", call.ben_id);
    let news = call.h.hub.subscribe();
    send(&call, "POST", &uri, &call.ava, None).await;
    assert_told(news, call.channel_id());
    assert_ended(&call.lengths().await);
}

/// Blocking takes only the blocked member off, so the blocker still on the call keeps it going.
#[tokio::test]
async fn blocking_while_the_blocker_stays_on_the_call_does_not_end_it() {
    let call = answered().await;
    let uri = format!("/blocks/{}", call.ben_id);
    send(&call, "POST", &uri, &call.ava, None).await;
    assert_eq!(call.lengths().await, [None], "Ava is still on the call");

    call.leaves(&call.ava).await;
    assert_ended(&call.lengths().await);
}

#[tokio::test]
async fn timing_out_the_last_member_on_a_call_ends_it() {
    let call = answered().await;
    call.leaves(&call.ava).await;
    assert_eq!(call.lengths().await, [None], "Ben is still on the call");

    let uri = format!("/members/{}/timeout", call.ben_id);
    let body = json!({ "duration_seconds": 300 });
    let news = call.h.hub.subscribe();
    send(&call, "PUT", &uri, &call.ava, Some(body)).await;
    assert_told(news, call.channel_id());
    assert_ended(&call.lengths().await);
}

#[tokio::test]
async fn the_last_member_on_a_call_leaving_the_group_ends_it() {
    let mut call = answered().await;
    let (_, cat_id) = register_token_id(&call.h.store, "cat").await;
    let others = [call.ben_id.to_string(), cat_id];
    let body = json!({ "id": Uuid::now_v7().to_string(), "user_ids": others });
    let group = send(&call, "POST", "/dms/groups", &call.ava, Some(body)).await;
    call.channel = group["channel_id"].as_str().unwrap().to_owned();
    call.ring_and_answer().await;
    tokio::time::sleep(TALK).await;
    call.leaves(&call.ava).await;
    assert_eq!(call.lengths().await, [None], "Ben is still on the call");

    let uri = format!("/dms/groups/{}/leave", call.channel);
    let news = call.h.hub.subscribe();
    send(&call, "POST", &uri, &call.ben, None).await;
    assert_told(news, call.channel_id());
    assert_ended(&call.lengths().await);
}
