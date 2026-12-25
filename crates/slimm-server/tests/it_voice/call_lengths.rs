// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How long an answered DM call lasted: stored on its record when nobody is left on it.

use std::time::{Duration, Instant};

use axum::Router;
use axum::http::StatusCode;
use serde_json::json;
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::store::{AfkAction, AfkSettings};
use slimm_server::voice::VoiceService;
use tower::ServiceExt;

use super::call_records::{Harness, calls_in, harness, harness_with_sfu, open_dm, ring};
use crate::support;
use support::app::{
    json_body, register_token_id as register, request_bare as request, request_json,
};
use support::fake_sfu::{RecordingRoomService, spawn_sfu};

async fn beat(app: &Router, method: &str, channel_id: &str, token: &str) {
    let response = app
        .clone()
        .oneshot(request(
            method,
            &format!("/channels/{channel_id}/voice/heartbeat"),
            Some(token),
        ))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::NO_CONTENT);
}

/// Ava rings, Ben answers, they talk, and both hang up: the row left in the transcript
/// must say how long that took, and the DM's live connections must be told.
#[tokio::test]
async fn an_answered_call_gets_its_length_when_the_last_member_leaves() {
    let h = harness().await;
    let (ava_token, _) = register(&h.store, "ava").await;
    let (ben_token, ben_id) = register(&h.store, "ben").await;
    let channel_id = open_dm(&h.app, &ava_token, &ben_id).await;
    assert_eq!(ring(&h.app, &channel_id, &ava_token).await, StatusCode::OK);
    beat(&h.app, "POST", &channel_id, &ben_token).await;
    let mut events = h.hub.subscribe();
    tokio::time::sleep(std::time::Duration::from_millis(60)).await;

    beat(&h.app, "DELETE", &channel_id, &ava_token).await;
    let still = calls_in(&h.app, &channel_id, &ben_token).await;
    assert!(
        still[0]["call"]["duration_ms"].is_null(),
        "Ben is still on the call, so it has not ended"
    );
    beat(&h.app, "DELETE", &channel_id, &ben_token).await;

    let calls = calls_in(&h.app, &channel_id, &ben_token).await;
    let length = calls[0]["call"]["duration_ms"].as_i64();
    assert!(length.is_some_and(|ms| ms >= 60), "stored: {length:?}");
    let mut told = None;
    while let Ok(event) = events.try_recv() {
        if let slimm_server::hub::Event::Message(slimm_server::hub::MessageEvent::Edited {
            call: Some(call),
            ..
        }) = event
        {
            told = call.duration_ms;
        }
    }
    assert_eq!(told, length, "the DM was told the record changed");
}

/// A second end, or a shorter length arriving late, must not rewrite the stored one.
#[tokio::test]
async fn a_later_end_never_shrinks_a_stored_length() {
    let h = harness().await;
    let (ava_token, _) = register(&h.store, "ava").await;
    let (ben_token, ben_id) = register(&h.store, "ben").await;
    let channel_id = open_dm(&h.app, &ava_token, &ben_id).await;
    assert_eq!(ring(&h.app, &channel_id, &ava_token).await, StatusCode::OK);
    beat(&h.app, "POST", &channel_id, &ben_token).await;
    beat(&h.app, "DELETE", &channel_id, &ava_token).await;
    beat(&h.app, "DELETE", &channel_id, &ben_token).await;
    let calls = calls_in(&h.app, &channel_id, &ben_token).await;
    let message_id = slimm_server::ids::MessageId(
        uuid::Uuid::parse_str(calls[0]["id"].as_str().unwrap()).unwrap(),
    );
    let stored = calls[0]["call"]["duration_ms"].as_i64().unwrap();

    assert!(
        h.store
            .set_call_duration(message_id, stored + 5_000)
            .await
            .unwrap()
            .is_some()
    );
    assert!(
        h.store
            .set_call_duration(message_id, 1)
            .await
            .unwrap()
            .is_none()
    );
    beat(&h.app, "DELETE", &channel_id, &ben_token).await;
    let after = calls_in(&h.app, &channel_id, &ben_token).await;
    assert_eq!(after[0]["call"]["duration_ms"], stored + 5_000);
}

async fn sfu_reports(app: &Router, event: &str, channel_id: &str, who: &str) {
    let body = serde_json::json!({
        "event": event,
        "room": { "name": format!("channel-{channel_id}") },
        "participant": { "identity": who, "sid": format!("PA_{who}") },
    });
    let signed = support::livekit_webhook::webhook_request(
        body,
        "APItestkey",
        "a-test-secret-of-at-least-32-characters",
    );
    let status = app.clone().oneshot(signed).await.unwrap().status();
    assert_eq!(status, StatusCode::NO_CONTENT);
}

/// Closing the app leaves no hangup request; the SFU's leave webhook is what ends the call then.
#[tokio::test]
async fn the_sfu_reporting_the_last_leave_gives_the_call_its_length() {
    let h = harness().await;
    let (ava_token, ava_id) = register(&h.store, "ava").await;
    let (ben_token, ben_id) = register(&h.store, "ben").await;
    let channel_id = open_dm(&h.app, &ava_token, &ben_id).await;
    assert_eq!(ring(&h.app, &channel_id, &ava_token).await, StatusCode::OK);
    beat(&h.app, "POST", &channel_id, &ben_token).await;

    for who in [&ava_id, &ben_id] {
        sfu_reports(&h.app, "participant_left", &channel_id, who).await;
    }

    support::wait::wait_for("the call's length to be stored", || async {
        let calls = calls_in(&h.app, &channel_id, &ben_token).await;
        calls[0]["call"]["duration_ms"].as_i64()
    })
    .await;
}

/// A callee who answers and drops at once can have their first beat land after the SFU saw both
/// leave; no later leave comes, and an open call left behind would lend its start to the next one.
#[tokio::test]
async fn a_call_everyone_left_before_its_answer_was_recorded_is_finished_at_once() {
    let h = harness().await;
    let (ava_token, ava_id) = register(&h.store, "ava").await;
    let (ben_token, ben_id) = register(&h.store, "ben").await;
    let channel_id = open_dm(&h.app, &ava_token, &ben_id).await;
    assert_eq!(ring(&h.app, &channel_id, &ava_token).await, StatusCode::OK);
    for who in [&ava_id, &ben_id] {
        sfu_reports(&h.app, "participant_joined", &channel_id, who).await;
        sfu_reports(&h.app, "participant_left", &channel_id, who).await;
    }

    beat(&h.app, "POST", &channel_id, &ben_token).await;

    let calls = calls_in(&h.app, &channel_id, &ben_token).await;
    assert_eq!(calls[0]["call"]["outcome"], "answered");
    assert!(calls[0]["call"]["duration_ms"].as_i64().is_some());
}

/// A client that saw the call answered only learns its length from this frame.
#[tokio::test]
async fn the_edited_frame_of_a_finished_call_carries_its_length() {
    let h = harness().await;
    let (ava_token, _) = register(&h.store, "ava").await;
    let (ben_token, ben_id) = register(&h.store, "ben").await;
    let channel_id = open_dm(&h.app, &ava_token, &ben_id).await;
    assert_eq!(ring(&h.app, &channel_id, &ava_token).await, StatusCode::OK);
    beat(&h.app, "POST", &channel_id, &ben_token).await;
    let ctx = h.store.authenticate(&ben_token).await.unwrap().unwrap();
    let (ticket, _) = h.store.mint_ws_ticket(&ctx).await.unwrap();
    let addr = support::ws::serve(h.state.clone()).await;
    let mut ben = support::ws::connect(addr, &ticket).await;

    beat(&h.app, "DELETE", &channel_id, &ava_token).await;
    beat(&h.app, "DELETE", &channel_id, &ben_token).await;

    let frame = support::ws::read_frame_of_type(&mut ben, "message.edited").await;
    assert_eq!(frame["message"]["call"]["outcome"], "answered");
    assert!(frame["message"]["call"]["duration_ms"].as_i64().is_some());
    assert!(frame["message"]["edited_at"].is_null(), "nobody edited it");
}

/// Everyone in one DM, with Ava's call to Ben answered.
pub(super) struct Answered {
    pub(super) h: Harness,
    pub(super) ava: String,
    pub(super) ava_id: UserId,
    pub(super) ben: String,
    pub(super) ben_id: UserId,
    pub(super) channel: String,
}

impl Answered {
    pub(super) async fn new() -> Self {
        Self::on(harness().await).await
    }

    pub(super) async fn on(h: Harness) -> Self {
        let (ava, ava_id) = register(&h.store, "ava").await;
        let (ben, ben_id) = register(&h.store, "ben").await;
        let channel = open_dm(&h.app, &ava, &ben_id).await;
        let call = Self {
            h,
            ava,
            ava_id: UserId(ava_id.parse().unwrap()),
            ben,
            ben_id: UserId(ben_id.parse().unwrap()),
            channel,
        };
        call.ring_and_answer().await;
        call
    }

    pub(super) async fn ring_and_answer(&self) {
        let rang = ring(&self.h.app, &self.channel, &self.ava).await;
        assert_eq!(rang, StatusCode::OK);
        self.joins(&self.ben).await;
    }

    pub(super) async fn joins(&self, who: &str) {
        beat(&self.h.app, "POST", &self.channel, who).await;
    }

    pub(super) async fn leaves(&self, who: &str) {
        beat(&self.h.app, "DELETE", &self.channel, who).await;
    }

    pub(super) fn channel_id(&self) -> ChannelId {
        ChannelId(self.channel.parse().unwrap())
    }

    /// Makes Ben's last beat `seconds` old.
    fn ben_last_beat(&self, seconds: u64) {
        let at = Instant::now() - Duration::from_secs(seconds);
        self.h
            .voice
            .record_heartbeat_at_for_test(self.ben_id, self.channel_id(), at);
    }

    /// Every record's length, oldest call first.
    pub(super) async fn lengths(&self) -> Vec<Option<i64>> {
        let mut calls = calls_in(&self.h.app, &self.channel, &self.ava).await;
        calls.sort_by_key(|m| m["seq"].as_i64());
        calls
            .iter()
            .map(|m| m["call"]["duration_ms"].as_i64())
            .collect()
    }
}

pub(super) const TALK: Duration = Duration::from_millis(60);

/// Ben leaves while Ava waits, and Ava rings him again: both calls were answered, so both have a length.
#[tokio::test]
async fn a_call_answered_again_while_the_caller_waited_gives_both_records_a_length() {
    let call = Answered::new().await;
    tokio::time::sleep(TALK).await;
    call.leaves(&call.ben).await;
    let mut events = call.h.hub.subscribe();
    call.ring_and_answer().await;

    let lengths = call.lengths().await;
    assert!(lengths[0].is_some_and(|ms| ms >= 60), "first: {lengths:?}");
    assert_eq!(lengths[1], None, "the second call is still going");
    let mut told = None;
    while let Ok(event) = events.try_recv() {
        if let slimm_server::hub::Event::Message(slimm_server::hub::MessageEvent::Edited {
            call: Some(call),
            ..
        }) = event
        {
            told = call.duration_ms;
        }
    }
    assert_eq!(told, lengths[0], "the DM was told about the first record");

    call.leaves(&call.ava).await;
    call.leaves(&call.ben).await;
    let ended = call.lengths().await;
    assert_eq!(ended[0], lengths[0]);
    assert!(ended[1].is_some(), "second: {ended:?}");
}

/// One late beat is not a hangup, or the other side dropping for a moment ends the record early.
#[tokio::test]
async fn a_member_whose_beat_is_late_keeps_the_call_going() {
    let call = Answered::new().await;
    call.ben_last_beat(25);
    call.leaves(&call.ava).await;
    assert_eq!(call.lengths().await, [None], "Ben is still on the call");

    call.joins(&call.ava).await;
    call.joins(&call.ben).await;
    tokio::time::sleep(TALK).await;
    call.leaves(&call.ava).await;
    call.leaves(&call.ben).await;
    let lengths = call.lengths().await;
    assert!(lengths[0].is_some_and(|ms| ms >= 60), "{lengths:?}");
}

/// A killed app never says goodbye, so the sweep that gives up on its beats has to end the call.
#[tokio::test]
async fn a_member_who_vanished_still_ends_the_call() {
    let call = Answered::new().await;
    call.ben_last_beat(200);
    call.leaves(&call.ava).await;
    assert_eq!(call.lengths().await, [None], "not given up on yet");

    slimm_server::sweep_voice_calls(&call.h.store, &call.h.voice, &call.h.hub).await;
    assert!(call.lengths().await[0].is_some());
}

/// The AFK timeout drops the heartbeat itself, so the member's own hangup finds nothing left to end.
#[tokio::test]
async fn the_afk_timeout_taking_the_last_member_out_ends_the_call() {
    let sfu = RecordingRoomService::default();
    let call = Answered::on(harness_with_sfu(&spawn_sfu(sfu.clone()).await).await).await;
    sfu.seat(&[call.ava_id, call.ben_id]);
    let (store, voice, hub) = (&call.h.store, &call.h.voice, &call.h.hub);
    let settings = AfkSettings {
        timeout_minutes: 1,
        action: AfkAction::Disconnect,
        channel_id: None,
    };
    store.set_afk_settings(settings).await.unwrap();
    let start = Instant::now();
    let later = |seconds| start + Duration::from_secs(seconds);
    let afk = voice.afk();
    afk.report_at(call.ava_id, call.channel_id(), false, start);
    afk.report_at(call.ben_id, call.channel_id(), false, later(60));

    slimm_server::afk_pass_at(store, voice, hub, later(70)).await;
    assert_eq!(sfu.removed.lock().unwrap().len(), 1, "only Ava is silent");
    assert_eq!(call.lengths().await, [None], "Ben is still on the call");

    slimm_server::afk_pass_at(store, voice, hub, later(130)).await;
    assert_eq!(sfu.removed.lock().unwrap().len(), 2);
    assert!(call.lengths().await[0].is_some());
}

/// Main deploys on merge, so a restart in the middle of a call is ordinary.
#[tokio::test]
async fn a_call_going_on_across_a_restart_still_gets_its_length() {
    let sfu = RecordingRoomService::default();
    let url = spawn_sfu(sfu.clone()).await;
    let call = Answered::on(harness_with_sfu(&url).await).await;
    sfu.seat(&[call.ava_id, call.ben_id]);
    tokio::time::sleep(TALK).await;
    let restarted = VoiceService::for_test(
        &url,
        "APItestkey",
        "a-test-secret-of-at-least-32-characters",
    );

    slimm_server::reconcile_on_startup(&call.h.store, &restarted, &call.h.hub).await;

    let open = restarted.open_calls().take(call.channel_id());
    let calls = calls_in(&call.h.app, &call.channel, &call.ava).await;
    let open = open.expect("the call is taken up again");
    assert_eq!(calls[0]["id"], open.message_id.to_string());
}

/// The live frame is gone for an app that was offline, so the op stream has to carry the length.
#[tokio::test]
async fn an_offline_client_learns_a_calls_length_from_sync() {
    let call = Answered::new().await;
    call.leaves(&call.ava).await;
    call.leaves(&call.ben).await;
    let length = call.lengths().await[0].unwrap();

    let body = json!({ "scopes": [
        { "channel_id": call.channel, "after_seq": 99, "after_op_seq": 0 }
    ] });
    let response = call
        .h
        .app
        .clone()
        .oneshot(request_json("POST", "/sync", &call.ben, body))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    let body = json_body(response).await;
    let ops = body["scopes"][0]["ops"].as_array().unwrap();
    assert_eq!(ops.len(), 1, "{ops:?}");
    assert_eq!(ops[0]["kind"], "edit");
    assert_eq!(ops[0]["call"]["outcome"], "answered");
    assert_eq!(ops[0]["call"]["duration_ms"], length);
}
