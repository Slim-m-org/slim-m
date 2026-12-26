// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A private call going on while the server restarts, which main does on every merge: its record
//! still gets its length, and never one that is too short or somebody else's.

use std::time::{Duration, Instant};

use axum::Router;
use slimm_server::ids::UserId;
use slimm_server::permissions::Permissions;
use slimm_server::voice::VoiceService;

use super::call_lengths::{Answered, TALK, beat, sfu_reports};
use super::call_records::harness_with_sfu;
use crate::support;
use support::fake_sfu::{RecordingRoomService, spawn_sfu};

/// An answered call the SFU reported both joins of, so both have a session open.
struct Before {
    sfu: RecordingRoomService,
    url: String,
    call: Answered,
    answered_at: i64,
}

/// The server started again: nothing in memory, the same database and SFU.
struct After {
    app: Router,
    voice: VoiceService,
}

async fn before() -> Before {
    let sfu = RecordingRoomService::default();
    let url = spawn_sfu(sfu.clone()).await;
    let call = Answered::on(harness_with_sfu(&url).await).await;
    for who in [call.ava_id, call.ben_id] {
        let who = who.to_string();
        sfu_reports(&call.h.app, "participant_joined", &call.channel, &who).await;
    }
    let open = call
        .h
        .store
        .unfinished_answered_call(call.channel_id())
        .await
        .unwrap()
        .expect("an answered call without a length");
    let answered_at = open.answered_at_ms;
    sfu.seat_joined(&[
        (call.ava_id, answered_at - 5_000),
        (call.ben_id, answered_at - 500),
    ]);
    tokio::time::sleep(TALK).await;
    Before {
        sfu,
        url,
        call,
        answered_at,
    }
}

impl Before {
    async fn restart(&self) -> After {
        let voice = VoiceService::for_test(
            &self.url,
            "APItestkey",
            "a-test-secret-of-at-least-32-characters",
        );
        slimm_server::reconcile_on_startup(&self.call.h.store, &voice, &self.call.h.hub).await;
        let app = support::app::builder(self.call.h.store.clone())
            .hub(self.call.h.hub.clone())
            .voice(voice.clone())
            .router();
        After { app, voice }
    }

    async fn leaves(&self, after: &After, who: UserId) {
        let who = who.to_string();
        sfu_reports(&after.app, "participant_left", &self.call.channel, &who).await;
    }

    async fn length(&self) -> Option<i64> {
        self.call.lengths().await[0]
    }

    async fn wait_for_length(&self) -> i64 {
        support::wait::wait_for("the call's length", || self.length()).await
    }
}

#[tokio::test]
async fn a_call_going_on_across_a_restart_still_gets_its_length() {
    let b = before().await;
    let after = b.restart().await;
    b.leaves(&after, b.call.ava_id).await;
    b.leaves(&after, b.call.ben_id).await;
    assert!(b.wait_for_length().await >= 60);
}

/// Apps beat every 15 seconds, so right after a restart nobody has beaten yet.
#[tokio::test]
async fn the_first_to_leave_after_a_restart_does_not_end_the_call() {
    let b = before().await;
    let after = b.restart().await;

    b.leaves(&after, b.call.ava_id).await;
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(b.length().await, None, "Ben is still on the call");

    beat(&after.app, "DELETE", &b.call.channel, &b.call.ben).await;
    assert!(b.wait_for_length().await >= 300);
}

/// A leave the server was not up to hear must not leave the call open for the next one to end.
#[tokio::test]
async fn a_call_whose_last_leave_was_missed_ends_when_nobody_beats() {
    let b = before().await;
    let after = b.restart().await;
    b.sfu.seat(&[]);
    let long_ago = Instant::now() - Duration::from_secs(200);
    for who in [b.call.ava_id, b.call.ben_id] {
        assert!(after.voice.has_heartbeat(who, b.call.channel_id()));
        after
            .voice
            .record_heartbeat_at_for_test(who, b.call.channel_id(), long_ago);
    }

    slimm_server::sweep_voice_calls(&b.call.h.store, &after.voice, &b.call.h.hub).await;
    assert!(b.length().await.is_some());
}

#[tokio::test]
async fn somebody_who_came_after_the_call_does_not_stretch_it() {
    let b = before().await;
    b.sfu
        .seat_joined(&[(b.call.ava_id, b.answered_at + 3_600_000)]);
    let after = b.restart().await;
    assert_eq!(
        after.voice.open_calls().take(b.call.channel_id()),
        None,
        "that call ended while the server was away"
    );
    assert!(after.voice.calls().is_empty());
}

#[tokio::test]
async fn a_bot_left_alone_does_not_keep_the_call_open() {
    let b = before().await;
    let store = &b.call.h.store;
    let bot = store
        .create_bot("dj", "DJ", Permissions::NONE, b.call.ava_id)
        .await
        .unwrap()
        .bot
        .user_id;
    b.sfu.seat_joined(&[(bot, b.answered_at - 100)]);
    let after = b.restart().await;
    assert_eq!(after.voice.open_calls().take(b.call.channel_id()), None);
}

/// The call server often restarts together with this one.
#[tokio::test]
async fn a_call_is_taken_up_once_the_sfu_answers_again() {
    let b = before().await;
    b.sfu.fail_listings(true);
    let after = b.restart().await;
    assert!(after.voice.calls().is_empty());

    b.sfu.fail_listings(false);
    slimm_server::retry_deferred_reopens(&b.call.h.store, &after.voice).await;
    assert_eq!(after.voice.calls().len(), 2);
    b.leaves(&after, b.call.ava_id).await;
    b.leaves(&after, b.call.ben_id).await;
    assert!(b.wait_for_length().await >= 60);
}
