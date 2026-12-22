// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! "hey space, kick NAME" and "timeout NAME": the server only offers the speaker who the name could
//! mean, over a private frame, and changes nothing. See docs/decisions/0113-call-transcripts.md.

use std::time::Duration;

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::ids::UserId;
use slimm_server::permissions::Permissions;
use slimm_server::store::{ProfileUpdate, TranscriptionMode};

use crate::support;
use support::call_audio_world::{Person, Rig};
use support::fake_sfu::{RecordingRoomService, spawn_sfu};
use support::wait::wait_for;
use support::ws::{Client, assert_no_frame_of_type, connect, serve, wait_for_frame};

/// The runtime re-reads the switch, and who is on the call, every 5 s.
const REFRESH: Duration = Duration::from_millis(5_500);
const HEARD: Duration = Duration::from_secs(4);
const FRAME: &str = "voice.command_confirm";

struct Scene {
    rig: Rig,
    sfu: RecordingRoomService,
    addr: std::net::SocketAddr,
}

/// A transcribed call with spoken commands on, a real SFU stand-in, and `people` members besides the owner.
async fn scene(name: &str, people: usize) -> Scene {
    let sfu = RecordingRoomService::default();
    let url = spawn_sfu(sfu.clone()).await;
    let rig = Rig::start_with_sfu(name, people, &url).await;
    rig.store
        .set_call_transcription(TranscriptionMode::Always)
        .await
        .unwrap();
    let body = json!({ "voice_commands": true });
    let (status, _) = rig
        .call(&rig.admin, "PATCH", "/space/settings", Some(body))
        .await;
    assert_eq!(status, StatusCode::OK);
    let addr = serve(rig.state.clone()).await;
    Scene { rig, sfu, addr }
}

impl Scene {
    /// A member who is in the Space and holds no role.
    async fn member(&self, username: &str, display: &str) -> Person {
        let user = self.rig.store.create_user(username, display).await.unwrap();
        let token = self
            .rig
            .store
            .open_session(user.id, "t")
            .await
            .unwrap()
            .access_token;
        Person { id: user.id, token }
    }

    async fn socket(&self, who: &Person) -> Client {
        let (_, minted) = self
            .rig
            .call(who, "POST", "/auth/ws-ticket", Some(json!({})))
            .await;
        connect(self.addr, minted["ticket"].as_str().unwrap()).await
    }

    /// Seats everyone in the SFU, joins `speaker` and the rest by webhook, and waits for the speaker to be heard.
    async fn on_the_call(&self, speaker: &Person, others: &[&Person]) {
        let mut seated = vec![speaker.id];
        seated.extend(others.iter().map(|p| p.id));
        self.sfu
            .seat_in(&format!("channel-{}", self.rig.channel), &seated);
        self.rig
            .state
            .voice
            .record_heartbeat_reporting_new(speaker.id, self.rig.channel);
        self.rig.join(speaker).await;
        for other in others {
            self.rig.join(other).await;
        }
        let id = speaker.id.to_string();
        wait_for("the speaker to be heard", || {
            let heard = self
                .rig
                .listener
                .include_sets()
                .last()
                .is_some_and(|s| s.contains(&id));
            async move { heard.then_some(()) }
        })
        .await;
        tokio::time::sleep(REFRESH).await;
    }

    fn says(&self, who: &Person, text: &str) {
        self.rig
            .listener
            .segment(&self.rig.session_id(), &who.id.to_string(), text);
    }

    /// A later line: the cooldown counts from the line's own time, which `says` keeps fixed.
    fn says_later(&self, who: &Person, text: &str) {
        self.rig.listener.segment_at(
            (&self.rig.session_id(), &who.id.to_string()),
            text,
            (8_000, 9_500),
        );
    }

    fn seat(&self, users: &[UserId]) {
        self.sfu
            .seat_in(&format!("channel-{}", self.rig.channel), users);
    }
}

fn usernames(frame: &Value) -> Vec<String> {
    frame["candidates"]
        .as_array()
        .unwrap()
        .iter()
        .map(|c| c["username"].as_str().unwrap().to_owned())
        .collect()
}

async fn confirm(ws: &mut Client) -> Value {
    wait_for_frame(ws, FRAME, HEARD)
        .await
        .expect("a voice.command_confirm frame")
}

#[tokio::test]
async fn the_speaker_gets_one_frame_and_nothing_is_done() {
    let s = scene("spoken-mod-offer", 0).await;
    let alex = s.member("alex", "Alex").await;
    let admin = s.rig.admin.clone();
    let mut ws = s.socket(&admin).await;
    s.on_the_call(&admin, &[&alex]).await;

    s.says(&admin, "Hey space, kick Alex please.");
    let frame = confirm(&mut ws).await;
    assert_eq!(frame["action"], "eject");
    assert_eq!(frame["heard"], "alex");
    assert_eq!(frame["channel_id"], s.rig.channel.to_string());
    assert_eq!(frame["more"], false);
    assert_eq!(usernames(&frame), vec!["alex"]);
    assert_eq!(frame["candidates"][0]["user_id"], alex.id.to_string());
    assert_eq!(frame["candidates"][0]["display_name"], "Alex");
    assert!(frame["candidates"][0].get("was").is_none());
    assert_no_frame_of_type(&mut ws, FRAME).await;

    assert!(s.sfu.removed.lock().unwrap().is_empty());
    assert!(s.rig.store.member_timeout(alex.id).await.unwrap().is_none());
    let history = s.rig.store.moderation_history(None, &[], 50).await.unwrap();
    assert!(history.is_empty());
}

#[tokio::test]
async fn a_speaker_who_is_no_longer_on_the_call_gets_no_names() {
    let s = scene("spoken-mod-left", 0).await;
    let alex = s.member("alex", "Alex").await;
    let admin = s.rig.admin.clone();
    let mut ws = s.socket(&admin).await;
    s.on_the_call(&admin, &[&alex]).await;
    s.seat(&[alex.id]);

    s.says(&admin, "Hey space, kick Alex");
    assert!(
        wait_for_frame(&mut ws, FRAME, Duration::from_secs(2))
            .await
            .is_none()
    );
}

#[tokio::test]
async fn a_slow_sfu_does_not_hold_up_the_lines_after_a_kick() {
    let s = scene("spoken-mod-slow", 0).await;
    let alex = s.member("alex", "Alex").await;
    let admin = s.rig.admin.clone();
    let mut ws = s.socket(&admin).await;
    s.on_the_call(&admin, &[&alex]).await;
    s.sfu.delay_listing(Duration::from_secs(3));
    let session = s.rig.session_id();
    let who = admin.id.to_string();
    let id = slimm_server::ids::CallTranscriptId(session.parse().unwrap());

    s.says(&admin, "Hey space, kick Alex");
    s.rig
        .listener
        .segment_at((&session, &who), "Hey space, mark that", (8_000, 9_500));
    let stored = wait_for("the mark before the SFU answers", || {
        let store = s.rig.store.clone();
        async move { (!store.call_transcript_marks(id).await.unwrap().is_empty()).then_some(()) }
    });
    tokio::time::timeout(Duration::from_millis(1_500), stored)
        .await
        .expect("the mark waited for the SFU");
    confirm(&mut ws).await;
}

#[tokio::test]
async fn a_timeout_frame_carries_its_length() {
    let s = scene("spoken-mod-length", 0).await;
    let alex = s.member("alex", "Alex").await;
    let admin = s.rig.admin.clone();
    let mut ws = s.socket(&admin).await;
    s.on_the_call(&admin, &[&alex]).await;

    s.says(&admin, "Hey space, time out Alex for ten minutes.");
    let frame = confirm(&mut ws).await;
    assert_eq!(frame["action"], "time_out");
    assert_eq!(frame["duration_seconds"], 600);
    assert!(s.rig.store.member_timeout(alex.id).await.unwrap().is_none());
}

#[tokio::test]
async fn nobody_matching_still_answers_with_an_empty_list() {
    let s = scene("spoken-mod-empty", 0).await;
    let alex = s.member("alex", "Alex").await;
    let admin = s.rig.admin.clone();
    let mut ws = s.socket(&admin).await;
    s.on_the_call(&admin, &[&alex]).await;

    s.says(&admin, "Hey space, kick Zachary.");
    let frame = confirm(&mut ws).await;
    assert_eq!(frame["heard"], "zachary");
    assert!(usernames(&frame).is_empty());
}

#[tokio::test]
async fn another_members_socket_gets_no_frame() {
    let s = scene("spoken-mod-private", 0).await;
    let alex = s.member("alex", "Alex").await;
    let admin = s.rig.admin.clone();
    let mut mine = s.socket(&admin).await;
    let mut theirs = s.socket(&alex).await;
    s.on_the_call(&admin, &[&alex]).await;

    s.says(&admin, "Hey space, kick Alex");
    confirm(&mut mine).await;
    assert_no_frame_of_type(&mut theirs, FRAME).await;
}

#[tokio::test]
async fn a_speaker_without_the_kick_permission_gets_nothing() {
    let s = scene("spoken-mod-no-permission", 1).await;
    let alex = s.member("alex", "Alex").await;
    let plain = s.rig.people[0].clone();
    let mut ws = s.socket(&plain).await;
    s.on_the_call(&plain, &[&alex]).await;

    s.says(&plain, "Hey space, kick Alex");
    s.says_later(&plain, "Hey space, timeout Alex");
    assert!(
        wait_for_frame(&mut ws, FRAME, Duration::from_secs(2))
            .await
            .is_none()
    );
}

#[tokio::test]
async fn a_channel_only_kick_grant_offers_a_kick_but_not_a_timeout() {
    let s = scene("spoken-mod-channel-grant", 1).await;
    let alex = s.member("alex", "Alex").await;
    let keeper = s.rig.people[0].clone();
    s.rig
        .store
        .set_member_overwrite(
            s.rig.channel,
            keeper.id,
            Permissions::VIEW_CHANNEL.union(Permissions::KICK_MEMBERS),
            Permissions::NONE,
        )
        .await
        .unwrap();
    let mut ws = s.socket(&keeper).await;
    s.on_the_call(&keeper, &[&alex]).await;

    s.says(&keeper, "Hey space, timeout Alex");
    assert!(
        wait_for_frame(&mut ws, FRAME, Duration::from_secs(2))
            .await
            .is_none()
    );
    s.says_later(&keeper, "Hey space, kick Alex");
    assert_eq!(usernames(&confirm(&mut ws).await), vec!["alex"]);
}

#[tokio::test]
async fn only_people_on_the_call_are_listed_and_never_the_speaker() {
    let s = scene("spoken-mod-on-the-call", 0).await;
    let here = s.member("here", "Alexa").await;
    let away = s.member("away", "Alexa").await;
    let admin = s.rig.admin.clone();
    let mut ws = s.socket(&admin).await;
    s.on_the_call(&admin, &[&here]).await;

    s.says(&admin, "Hey space, kick Alexa");
    let frame = confirm(&mut ws).await;
    assert_eq!(usernames(&frame), vec!["here"]);
    assert!(
        !frame["candidates"]
            .to_string()
            .contains(&away.id.to_string())
    );

    s.says_later(&admin, "Hey space, kick Owner");
    assert!(usernames(&confirm(&mut ws).await).is_empty());
}

#[tokio::test]
async fn two_alexes_are_both_listed_even_when_one_leaves_before_the_server_acts() {
    let s = scene("spoken-mod-left", 0).await;
    let first = s.member("one", "Alex").await;
    let second = s.member("two", "Alex").await;
    let admin = s.rig.admin.clone();
    let mut ws = s.socket(&admin).await;
    s.on_the_call(&admin, &[&first, &second]).await;

    s.rig.leave(&second).await;
    s.seat(&[admin.id, first.id]);
    s.says(&admin, "Hey space, kick Alex");
    assert_eq!(usernames(&confirm(&mut ws).await), vec!["one", "two"]);
}

#[tokio::test]
async fn a_renamed_member_is_still_listed_and_says_what_they_were() {
    let s = scene("spoken-mod-renamed", 0).await;
    let first = s.member("one", "Alex").await;
    let second = s.member("two", "Alex").await;
    let admin = s.rig.admin.clone();
    let mut ws = s.socket(&admin).await;
    s.on_the_call(&admin, &[&first, &second]).await;

    let rename = ProfileUpdate {
        display_name: Some("Zed"),
        ..ProfileUpdate::default()
    };
    s.rig.store.update_profile(second.id, rename).await.unwrap();
    s.says(&admin, "Hey space, kick Alex");
    let frame = confirm(&mut ws).await;
    assert_eq!(usernames(&frame), vec!["one", "two"]);
    assert!(frame["candidates"][0].get("was").is_none());
    assert_eq!(frame["candidates"][1]["display_name"], "Zed");
    assert_eq!(frame["candidates"][1]["was"], "Alex");
}

#[tokio::test]
async fn a_line_that_is_too_old_gives_no_frame_but_a_mark_that_old_still_works() {
    let s = scene("spoken-mod-old", 0).await;
    let alex = s.member("alex", "Alex").await;
    let admin = s.rig.admin.clone();
    let mut ws = s.socket(&admin).await;
    s.on_the_call(&admin, &[&alex]).await;
    let session = s.rig.session_id();
    let who = admin.id.to_string();

    s.rig
        .listener
        .segment_at((&session, &who), "Hey space, kick Alex", (-18_000, -16_000));
    assert!(
        wait_for_frame(&mut ws, FRAME, Duration::from_secs(2))
            .await
            .is_none()
    );

    s.rig
        .listener
        .segment_at((&session, &who), "Hey space, mark that", (-12_000, -10_500));
    let id = slimm_server::ids::CallTranscriptId(session.parse().unwrap());
    wait_for("the old mark", || {
        let store = s.rig.store.clone();
        async move { (!store.call_transcript_marks(id).await.unwrap().is_empty()).then_some(()) }
    })
    .await;
}

#[tokio::test]
async fn someone_the_webhook_missed_is_still_listed() {
    let s = scene("spoken-mod-newcomer", 0).await;
    let alex = s.member("alex", "Alex").await;
    let admin = s.rig.admin.clone();
    let mut ws = s.socket(&admin).await;
    s.on_the_call(&admin, &[]).await;
    s.seat(&[admin.id, alex.id]);

    s.says(&admin, "Hey space, kick Alex");
    assert_eq!(usernames(&confirm(&mut ws).await), vec!["alex"]);
}

#[tokio::test]
async fn an_unreachable_sfu_gives_no_frame() {
    let rig = Rig::start("spoken-mod-no-sfu", 1).await;
    rig.store
        .set_call_transcription(TranscriptionMode::Always)
        .await
        .unwrap();
    let body = json!({ "voice_commands": true });
    rig.call(&rig.admin, "PATCH", "/space/settings", Some(body))
        .await;
    let addr = serve(rig.state.clone()).await;
    let admin = rig.admin.clone();
    let (_, minted) = rig
        .call(&admin, "POST", "/auth/ws-ticket", Some(json!({})))
        .await;
    let mut ws = connect(addr, minted["ticket"].as_str().unwrap()).await;
    rig.state
        .voice
        .record_heartbeat_reporting_new(admin.id, rig.channel);
    rig.join(&admin).await;
    rig.join(&rig.people[0]).await;
    wait_for("the speaker to be heard", || {
        let heard = !rig.listener.of_type("start").is_empty();
        async move { heard.then_some(()) }
    })
    .await;
    tokio::time::sleep(REFRESH).await;

    rig.listener.segment(
        &rig.session_id(),
        &admin.id.to_string(),
        "Hey space, kick P0",
    );
    assert!(
        wait_for_frame(&mut ws, FRAME, Duration::from_secs(2))
            .await
            .is_none()
    );
}

#[tokio::test]
async fn nothing_is_offered_without_the_phrase() {
    let s = scene("spoken-mod-no-phrase", 0).await;
    let alex = s.member("alex", "Alex").await;
    let admin = s.rig.admin.clone();
    let mut ws = s.socket(&admin).await;
    s.on_the_call(&admin, &[&alex]).await;

    s.says(&admin, "kick Alex");
    s.says(&admin, "timeout Alex for five minutes");
    s.says(&admin, "hey space, kick off the meeting");
    assert!(
        wait_for_frame(&mut ws, FRAME, Duration::from_secs(2))
            .await
            .is_none()
    );
}
