// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! When a channel hears that somebody was taken off its call: once LiveKit let go, and only then.

use std::time::Duration;

use serde_json::{Value, json};
use slimm_server::hub::Event;
use slimm_server::ids::ChannelId;
use tokio::sync::broadcast::Receiver;
use tower::ServiceExt;

use super::call_lengths::Answered;
use super::call_records::harness_with_sfu;
use crate::support;
use support::app::{json_body, request};
use support::fake_sfu::{RecordingRoomService, spawn_sfu};

const REMOVAL: Duration = Duration::from_millis(150);

/// Ava and Ben on an answered call, both listed by the SFU.
async fn on_a_call() -> (Answered, RecordingRoomService) {
    let recorder = RecordingRoomService::default();
    let sfu = spawn_sfu(recorder.clone()).await;
    let call = Answered::on(harness_with_sfu(&sfu).await).await;
    recorder.seat(&[call.ava_id, call.ben_id]);
    (call, recorder)
}

async fn listed(call: &Answered) -> Vec<String> {
    let uri = format!("/channels/{}/voice/roster", call.channel);
    let asked = request("GET", &uri, Some(&call.ava), None);
    let answer = json_body(call.h.app.clone().oneshot(asked).await.unwrap()).await;
    let people = answer["participants"].as_array().unwrap();
    people
        .iter()
        .map(|p| p["user_id"].as_str().unwrap().to_owned())
        .collect()
}

async fn act(call: &Answered, method: &str, uri: String, body: Option<Value>) {
    let asked = request(method, &uri, Some(&call.ava), body);
    let status = call.h.app.clone().oneshot(asked).await.unwrap().status();
    assert!(status.is_success(), "{method} {uri}: {status}");
}

async fn time_out_ben(call: &Answered) {
    let uri = format!("/members/{}/timeout", call.ben_id);
    act(call, "PUT", uri, Some(json!({ "duration_seconds": 300 }))).await;
}

async fn block_ben(call: &Answered) {
    act(call, "POST", format!("/blocks/{}", call.ben_id), None).await;
}

fn is_call_news(event: &Event, channel: ChannelId) -> bool {
    let event = match event {
        Event::Stamped { event, .. } => event,
        other => other,
    };
    matches!(event, Event::VoiceActivityChanged { channel_id } if *channel_id == channel)
}

async fn call_news(news: &mut Receiver<Event>, channel: ChannelId) {
    let heard = async { while !is_call_news(&news.recv().await.unwrap(), channel) {} };
    tokio::time::timeout(Duration::from_secs(10), heard)
        .await
        .expect("the channel was not told that somebody is off the call");
}

/// What a client sees that asks who is on the call the moment it is told, the roster having been
/// read before and during the removal.
async fn listed_when_told(call: &Answered, news: &mut Receiver<Event>) -> Vec<String> {
    tokio::time::sleep(REMOVAL / 3).await;
    assert_eq!(listed(call).await.len(), 2, "LiveKit has not let go yet");
    call_news(news, call.channel_id()).await;
    listed(call).await
}

#[tokio::test]
async fn the_roster_read_on_the_news_of_a_timeout_is_without_them() {
    let (call, recorder) = on_a_call().await;
    recorder.delay_removals(REMOVAL);
    assert_eq!(listed(&call).await.len(), 2);
    let mut news = call.h.hub.subscribe();

    let (_, left) = tokio::join!(time_out_ben(&call), listed_when_told(&call, &mut news));
    assert_eq!(left, [call.ava_id.to_string()]);
}

#[tokio::test]
async fn the_roster_read_on_the_news_of_a_block_is_without_them() {
    let (call, recorder) = on_a_call().await;
    recorder.delay_removals(REMOVAL);
    assert_eq!(listed(&call).await.len(), 2);
    let mut news = call.h.hub.subscribe();

    let (_, left) = tokio::join!(block_ben(&call), listed_when_told(&call, &mut news));
    assert_eq!(left, [call.ava_id.to_string()]);
}

/// They are still in the room then, so there is nothing to tell.
#[tokio::test]
async fn a_channel_is_not_told_when_livekit_does_not_let_go() {
    let (call, recorder) = on_a_call().await;
    recorder.fail_removals(true);
    let mut news = call.h.hub.subscribe();

    time_out_ben(&call).await;
    let told = std::iter::from_fn(|| news.try_recv().ok())
        .any(|event| is_call_news(&event, call.channel_id()));
    assert!(!told, "Ben is still on the call");
    assert_eq!(listed(&call).await.len(), 2);
}
