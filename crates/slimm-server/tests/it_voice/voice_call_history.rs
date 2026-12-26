// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A voice channel's call history (decision 0066), from signed LiveKit
//! webhook deliveries to `GET /channels/{id}/voice/calls`.

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::db;
use slimm_server::ids::{CanvasObjectId, ChannelId, UserId};
use slimm_server::store::{PlaceRequest, Store, VoiceEventKind};
use slimm_server::voice::VoiceService;
use tower::ServiceExt;

use crate::support;
use support::canvas::BoardChannels;
use support::livekit_webhook::webhook_request;

const API_KEY: &str = "APItestkey";
const API_SECRET: &str = "a-test-secret-of-at-least-32-characters";

fn signed_webhook(body: &Value) -> Request<Body> {
    webhook_request(body.clone(), API_KEY, API_SECRET)
}

struct World {
    app: Router,
    store: Store,
    owner: (String, String),
    kiki: (String, String),
    channel: String,
    _guard: support::TestDbGuard,
}

async fn session(store: &Store, name: &str) -> (String, String) {
    let account = store
        .create_account(name, name, "not-a-real-hash")
        .await
        .unwrap();
    store.bootstrap_deployment(account.id).await.unwrap();
    let token = store
        .open_session(account.id, "cli")
        .await
        .unwrap()
        .access_token;
    (token, account.id.to_string())
}

async fn world(prefix: &str) -> World {
    let (path, guard) = support::TestDbGuard::new(prefix);
    let config = Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..Config::default()
    };
    let store = Store::new(db::connect(&config).await.expect("connect + migrate"));
    // An address nothing listens on: the SFU never answers, so nobody counts as present.
    let voice = VoiceService::for_test("http://127.0.0.1:1", API_KEY, API_SECRET);
    let app = support::app::builder(store.clone()).voice(voice).router();
    let owner = session(&store, "owner").await;
    let kiki = session(&store, "kiki").await;
    let channel = store.create_voice_with_canvas("voice").await.unwrap();
    World {
        app,
        store,
        owner,
        kiki,
        channel: channel.id.to_string(),
        _guard: guard,
    }
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64
}

/// Long enough ago that the call it opens is past the history's drop-in cutoff.
const MINUTES_AGO: i64 = 5 * 60 * 1000;

impl World {
    /// A join written straight to the history, [`MINUTES_AGO`] in the past.
    async fn joined_earlier(&self, who: &str) {
        let channel = ChannelId(self.channel.parse().unwrap());
        let user = UserId(who.parse().unwrap());
        self.store
            .record_voice_event(
                channel,
                user,
                VoiceEventKind::Joined,
                now_ms() - MINUTES_AGO,
            )
            .await
            .unwrap();
    }

    async fn deliver(&self, event: &str, who: &str) {
        let body = json!({
            "event": event,
            "room": { "name": format!("channel-{}", self.channel) },
            "participant": { "identity": who },
        });
        let status = self
            .app
            .clone()
            .oneshot(signed_webhook(&body))
            .await
            .unwrap()
            .status();
        assert_eq!(status, StatusCode::NO_CONTENT);
    }

    async fn calls(&self, token: &str) -> (StatusCode, Value) {
        let uri = format!("/channels/{}/voice/calls", self.channel);
        let request = Request::builder()
            .uri(uri)
            .header("authorization", format!("Bearer {token}"))
            .body(Body::empty())
            .unwrap();
        let response = self.app.clone().oneshot(request).await.unwrap();
        let status = response.status();
        let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
            .await
            .unwrap();
        (
            status,
            serde_json::from_slice(&bytes).unwrap_or(Value::Null),
        )
    }

    /// The webhook writes in a spawned task, so a read waits for it to land.
    async fn calls_once(&self, token: &str, events: usize) -> Value {
        support::wait::wait_for("the webhook's events to reach the history", || async {
            let (status, body) = self.calls(token).await;
            assert_eq!(status, StatusCode::OK, "{body}");
            let seen: usize = body["calls"]
                .as_array()
                .unwrap()
                .iter()
                .map(|c| c["events"].as_array().unwrap().len())
                .sum();
            (seen >= events).then_some(body)
        })
        .await
    }
}

#[tokio::test]
async fn joins_and_leaves_become_a_call_with_its_timeline() {
    let w = world("slimm-call-history-basic").await;
    w.joined_earlier(&w.owner.1).await;
    w.deliver("participant_joined", &w.kiki.1).await;
    w.deliver("participant_joined", &w.kiki.1).await;
    w.deliver("participant_left", &w.kiki.1).await;
    w.deliver("participant_left", &w.owner.1).await;

    let body = w.calls_once(&w.owner.0, 4).await;
    assert_eq!(body["retention_days"], 30);
    let calls = body["calls"].as_array().unwrap();
    assert_eq!(calls.len(), 1, "{body}");
    let call = &calls[0];
    assert!(call["ended_at"].as_i64().is_some());
    let kinds: Vec<&str> = call["events"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| e["kind"].as_str().unwrap())
        .collect();
    assert_eq!(
        kinds,
        ["joined", "joined", "left", "left"],
        "the duplicate join is gone"
    );
}

#[tokio::test]
async fn a_call_left_open_by_a_missed_leave_reads_as_over() {
    let w = world("slimm-call-history-open").await;
    w.joined_earlier(&w.owner.1).await;
    w.deliver("participant_joined", &w.kiki.1).await;
    let body = w.calls_once(&w.owner.0, 2).await;
    assert!(
        body["calls"][0]["ended_at"].as_i64().is_some(),
        "nobody LiveKit reports is in it, so it is over: {body}"
    );
}

#[tokio::test]
async fn a_hidden_member_is_left_out_for_everyone_but_themselves() {
    let w = world("slimm-call-history-hidden").await;
    let third = session(&w.store, "third").await;
    let kiki = UserId(w.kiki.1.parse().unwrap());
    w.store
        .set_presence_visibility(kiki, slimm_server::presence::Visibility::Hidden)
        .await
        .unwrap();
    w.joined_earlier(&w.owner.1).await;
    w.deliver("participant_joined", &w.kiki.1).await;
    w.deliver("participant_joined", &third.1).await;
    w.deliver("participant_left", &w.owner.1).await;
    let mine = w.calls_once(&w.kiki.0, 4).await;
    let theirs = w.calls_once(&w.owner.0, 3).await;
    let ids = |body: &Value| -> Vec<String> {
        body["calls"][0]["events"]
            .as_array()
            .unwrap()
            .iter()
            .map(|e| e["user_id"].as_str().unwrap().to_owned())
            .collect()
    };
    assert!(ids(&mine).contains(&w.kiki.1), "kiki sees herself");
    assert!(!ids(&theirs).contains(&w.kiki.1), "nobody else sees kiki");
}

#[tokio::test]
async fn reading_needs_the_channel_and_old_events_are_swept() {
    let w = world("slimm-call-history-access").await;
    let channel = ChannelId(w.channel.parse().unwrap());
    let owner = UserId(w.owner.1.parse().unwrap());
    let long_ago = now_ms() - 40 * 24 * 60 * 60 * 1000;
    w.store
        .record_voice_event(channel, owner, VoiceEventKind::Joined, long_ago)
        .await
        .unwrap();
    let (status, body) = w.calls(&w.owner.0).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["calls"], json!([]), "past retention is never read");
    assert_eq!(w.store.sweep_voice_events().await.unwrap(), 1);

    let (outsider, outsider_id) = session(&w.store, "outsider").await;
    let deny = json!({"overwrites": [{
        "kind": "member", "id": outsider_id, "allow": 0,
        "deny": slimm_server::permissions::Permissions::VIEW_CHANNEL.bits(),
    }]});
    let request = Request::builder()
        .method("PUT")
        .uri(format!("/channels/{}/overwrites", w.channel))
        .header("authorization", format!("Bearer {}", w.owner.0))
        .header("content-type", "application/json")
        .body(Body::from(deny.to_string()))
        .unwrap();
    let status = w.app.clone().oneshot(request).await.unwrap().status();
    assert_eq!(status, StatusCode::OK);
    assert_eq!(w.calls(&outsider).await.0, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn what_landed_on_the_canvas_during_a_call_is_part_of_it() {
    let w = world("slimm-call-history-canvas").await;
    let channel = ChannelId(w.channel.parse().unwrap());
    let kiki = UserId(w.kiki.1.parse().unwrap());
    w.joined_earlier(&w.kiki.1).await;
    for _ in 0..3 {
        w.store
            .place_canvas_object(
                channel,
                kiki,
                CanvasObjectId::generate(),
                PlaceRequest {
                    kind: "stroke",
                    bounds: (0.0, 0.0, 1.0, 1.0),
                    props: "{}",
                    attachment: None,
                },
            )
            .await
            .expect("placed");
    }
    // Spaces the canvas events from the leave in whole milliseconds.
    tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    w.deliver("participant_left", &w.kiki.1).await;

    let body = w.calls_once(&w.owner.0, 2).await;
    let canvas = &body["calls"][0]["canvas"];
    assert_eq!(canvas.as_array().unwrap().len(), 1, "{body}");
    assert_eq!(canvas[0]["kind"], "stroke");
    assert_eq!(canvas[0]["count"], 3);
    assert_eq!(canvas[0]["user_id"], json!(w.kiki.1));
    assert_eq!(body["canvas_object_count"], 3);
}

/// A hidden board says nothing about itself in the history (decision 0139).
#[tokio::test]
async fn a_closed_board_reports_no_canvas_activity_and_no_objects() {
    let w = world("slimm-call-history-canvas-off").await;
    let channel = ChannelId(w.channel.parse().unwrap());
    let kiki = UserId(w.kiki.1.parse().unwrap());
    w.joined_earlier(&w.kiki.1).await;
    w.store
        .place_canvas_object(
            channel,
            kiki,
            CanvasObjectId::generate(),
            PlaceRequest {
                kind: "stroke",
                bounds: (0.0, 0.0, 1.0, 1.0),
                props: "{}",
                attachment: None,
            },
        )
        .await
        .expect("placed");
    tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    w.deliver("participant_joined", &w.owner.1).await;
    w.deliver("participant_left", &w.owner.1).await;
    w.deliver("participant_left", &w.kiki.1).await;
    w.store
        .update_channel_settings(
            channel,
            slimm_server::store::ChannelPatch {
                canvas_enabled: Some(false),
                ..Default::default()
            },
        )
        .await
        .unwrap()
        .unwrap();

    let body = w.calls_once(&w.owner.0, 4).await;
    assert_eq!(body["calls"][0]["canvas"], json!([]), "{body}");
    assert_eq!(body["canvas_object_count"], 0);
}

#[tokio::test]
async fn a_drop_in_under_a_minute_is_not_a_call() {
    let w = world("slimm-call-history-drop-in").await;
    let channel = ChannelId(w.channel.parse().unwrap());
    w.deliver("participant_joined", &w.owner.1).await;
    w.deliver("participant_left", &w.owner.1).await;
    support::wait::wait_for("the webhook's events to land", || async {
        (w.store.voice_events(channel).await.unwrap().len() == 2).then_some(())
    })
    .await;
    let (status, body) = w.calls(&w.owner.0).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["calls"], json!([]), "{body}");
}

impl World {
    /// `count` calls of ten minutes, one per hour, the newest one ending two hours ago.
    async fn past_calls(&self, count: i64) -> Vec<i64> {
        let channel = ChannelId(self.channel.parse().unwrap());
        let user = UserId(self.owner.1.parse().unwrap());
        let other = UserId(self.kiki.1.parse().unwrap());
        let mut starts = Vec::new();
        for n in 0..count {
            let start = now_ms() - (count - n + 1) * 3_600_000;
            for (user, kind, at) in [
                (user, VoiceEventKind::Joined, start),
                (other, VoiceEventKind::Joined, start + 1_000),
                (other, VoiceEventKind::Left, start + 500_000),
                (user, VoiceEventKind::Left, start + 600_000),
            ] {
                self.store
                    .record_voice_event(channel, user, kind, at)
                    .await
                    .unwrap();
            }
            starts.push(start);
        }
        starts
    }

    async fn calls_query(&self, query: &str) -> Value {
        let uri = format!("/channels/{}/voice/calls?{query}", self.channel);
        let request = Request::builder()
            .uri(uri)
            .header("authorization", format!("Bearer {}", self.owner.0))
            .body(Body::empty())
            .unwrap();
        let response = self.app.clone().oneshot(request).await.unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
            .await
            .unwrap();
        serde_json::from_slice(&bytes).unwrap()
    }
}

fn started_of(body: &Value) -> Vec<i64> {
    body["calls"]
        .as_array()
        .unwrap()
        .iter()
        .map(|c| c["started_at"].as_i64().unwrap())
        .collect()
}

#[tokio::test]
async fn paging_back_with_before_has_no_duplicate_and_no_gap() {
    let w = world("slimm-call-history-paging").await;
    let mut all = w.past_calls(25).await;
    all.reverse();

    let first = started_of(&w.calls_query("limit=10").await);
    let mut seen = first.clone();
    assert_eq!(first, all[..10]);
    loop {
        let before = *seen.last().unwrap();
        let page = started_of(&w.calls_query(&format!("limit=10&before={before}")).await);
        if page.is_empty() {
            break;
        }
        assert!(
            page.iter().all(|at| *at < before),
            "{page:?} not before {before}"
        );
        seen.extend(page);
    }
    assert_eq!(seen, all);
}

/// Quiet solo calls in between must not shorten a page, and a solo call with a drawing stays.
#[tokio::test]
async fn solo_calls_are_left_out_without_shortening_a_page() {
    let w = world("slimm-call-history-solo").await;
    let mut pairs = w.past_calls(6).await;
    pairs.reverse();
    let channel = ChannelId(w.channel.parse().unwrap());
    let user = UserId(w.owner.1.parse().unwrap());
    for start in &pairs {
        for (kind, at) in [
            (VoiceEventKind::Joined, start + 1_200_000),
            (VoiceEventKind::Left, start + 1_800_000),
        ] {
            w.store
                .record_voice_event(channel, user, kind, at)
                .await
                .unwrap();
        }
    }
    let now = now_ms();
    for (kind, at) in [
        (VoiceEventKind::Joined, now - 600_000),
        (VoiceEventKind::Left, now + 600_000),
    ] {
        w.store
            .record_voice_event(channel, user, kind, at)
            .await
            .unwrap();
    }
    w.store
        .place_canvas_object(
            channel,
            user,
            CanvasObjectId::generate(),
            PlaceRequest {
                kind: "stroke",
                bounds: (0.0, 0.0, 1.0, 1.0),
                props: "{}",
                attachment: None,
            },
        )
        .await
        .expect("placed");

    let first = started_of(&w.calls_query("limit=4").await);
    assert_eq!(first[0], now - 600_000, "the drawn-in solo call is listed");
    assert_eq!(first[1..], pairs[..3]);
    let next = w.calls_query(&format!("limit=4&before={}", first[3])).await;
    assert_eq!(started_of(&next), pairs[3..]);
}

#[tokio::test]
async fn a_call_with_several_transcripts_lists_them_all_oldest_first() {
    use slimm_server::ids::CallTranscriptId;
    use slimm_server::store::{NewTranscript, TranscriptionMode};
    let w = world("slimm-call-history-parts").await;
    let channel = ChannelId(w.channel.parse().unwrap());
    let user = UserId(w.owner.1.parse().unwrap());
    let start = now_ms() - 10 * 3_600_000;
    let end = start + 9 * 3_600_000;
    for (kind, at) in [(VoiceEventKind::Joined, start), (VoiceEventKind::Left, end)] {
        w.store
            .record_voice_event(channel, user, kind, at)
            .await
            .unwrap();
    }
    let mut ids = Vec::new();
    for hours in [0, 4, 8] {
        let id = CallTranscriptId::generate();
        let new = NewTranscript {
            id,
            channel_id: channel,
            started_at: start + hours * 3_600_000 + 1_000,
            mode: TranscriptionMode::Always,
            started_by: None,
        };
        w.store.begin_call_transcript(&new).await.unwrap();
        ids.push(id.to_string());
    }

    let body = w.calls_query("").await;
    let call = &body["calls"][0];
    assert_eq!(call["transcript_ids"], json!(ids), "{body}");
    assert_eq!(call["transcript_id"], json!(ids[2]));
}
