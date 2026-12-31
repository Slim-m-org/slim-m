// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The AFK timeout: the admin's setting, the sweep that acts on silence, and the muted AFK channel.
//!
//! The sweep runs against a fake room service that records what reaches the SFU, so a member being
//! moved or disconnected is proven by a real `RemoveParticipant` call and the event the account gets.

use std::time::{Duration, Instant};

use axum::Router;
use axum::http::StatusCode;
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use serde_json::{Value, json};
use slimm_server::hub::{Event, Hub, VoiceRemovalReason};
use slimm_server::ids::{ChannelId, DeviceId, UserId};
use slimm_server::store::{AfkAction, AfkSettings, Store};
use slimm_server::voice::{VoiceDevice, VoiceService};
use tokio::sync::broadcast::Receiver;
use tower::ServiceExt;

use crate::support;
use support::app::{json_body, request_authed as request};
use support::fake_sfu::{RecordingRoomService, spawn_sfu};

mod encrypted;
mod plan;
mod stays_out;

struct World {
    store: Store,
    voice: VoiceService,
    hub: Hub,
    recorder: RecordingRoomService,
    router: Router,
    root: UserId,
    _guard: support::TestDbGuard,
}

async fn world(name: &str) -> World {
    let recorder = RecordingRoomService::default();
    let url = spawn_sfu(recorder.clone()).await;
    let (store, guard) = support::new_store(name).await;
    let voice = VoiceService::for_test(&url, "key", "a-secret-at-least-32-chars-long!");
    let router = support::app::builder(store.clone())
        .voice(voice.clone())
        .router();
    let root = support::app::register_id(&store, "root").await;
    World {
        store,
        voice,
        hub: Hub::new(),
        recorder,
        router,
        root,
        _guard: guard,
    }
}

async fn settle(w: &World, settings: AfkSettings) {
    w.store.set_afk_settings(settings).await.unwrap();
}

/// A member on `channel` who has said they report speech, at `start`.
async fn seat(w: &World, channel: ChannelId, start: Instant) -> UserId {
    let name = format!("u{}", UserId::generate().0.simple());
    let user = w
        .store
        .create_account(&name, "Sam", "not-a-real-hash")
        .await
        .unwrap()
        .id;
    w.voice.record_heartbeat_at_for_test(user, channel, start);
    w.voice.afk().report_at(user, channel, false, start);
    w.recorder
        .seat_in(&slimm_server::voice::room_for_channel(channel), &[user]);
    user
}

fn removed_identities(w: &World) -> Vec<String> {
    w.recorder
        .removed
        .lock()
        .unwrap()
        .iter()
        .map(|call| call["identity"].as_str().unwrap().to_owned())
        .collect()
}

fn drain(rx: &mut Receiver<Event>) -> Vec<Event> {
    std::iter::from_fn(|| rx.try_recv().ok()).collect()
}

const MINUTE: Duration = Duration::from_secs(60);

#[tokio::test]
async fn a_silent_member_is_moved_to_the_afk_channel_after_the_timeout() {
    let w = world("slimm-afk-move").await;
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
    let user = seat(&w, lounge.id, start).await;
    let device = VoiceDevice {
        device_id: DeviceId::generate(),
        tab: None,
    };
    w.store.choose_call(user, lounge.id, &device).await.unwrap();
    let mut events = w.hub.subscribe();

    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE).await;
    assert!(
        removed_identities(&w).is_empty(),
        "exactly the timeout is not past it"
    );

    slimm_server::afk_pass_at(
        &w.store,
        &w.voice,
        &w.hub,
        start + MINUTE + Duration::from_secs(1),
    )
    .await;
    assert_eq!(removed_identities(&w), vec![user.to_string()]);
    assert!(drain(&mut events).iter().any(|event| matches!(
        event,
        Event::VoiceMoved { user_id, from_channel_id, to_channel_id, .. }
            if *user_id == user && *from_channel_id == lounge.id && *to_channel_id == afk.id
    )));
    let choice = w.store.call_choice(user).await.unwrap().unwrap();
    assert_eq!(
        (choice.channel_id, choice.device),
        (afk.id, device),
        "the device may only follow into, and stay in, the call on record"
    );
}

#[tokio::test]
async fn speaking_resets_the_timer() {
    let w = world("slimm-afk-speaking").await;
    let lounge = w.store.create_channel("lounge", "voice").await.unwrap();
    settle(
        &w,
        AfkSettings {
            timeout_minutes: 1,
            action: AfkAction::Disconnect,
            channel_id: None,
        },
    )
    .await;
    let start = Instant::now();
    let user = seat(&w, lounge.id, start).await;
    w.voice
        .afk()
        .report_at(user, lounge.id, true, start + Duration::from_secs(50));

    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + Duration::from_secs(90)).await;
    assert!(removed_identities(&w).is_empty());

    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + Duration::from_secs(111)).await;
    assert_eq!(removed_identities(&w), vec![user.to_string()]);
}

#[tokio::test]
async fn disconnect_ends_the_call_and_says_why() {
    let w = world("slimm-afk-disconnect").await;
    let lounge = w.store.create_channel("lounge", "voice").await.unwrap();
    settle(
        &w,
        AfkSettings {
            timeout_minutes: 1,
            action: AfkAction::Disconnect,
            channel_id: None,
        },
    )
    .await;
    let start = Instant::now();
    let user = seat(&w, lounge.id, start).await;
    let mut events = w.hub.subscribe();

    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 2).await;
    assert_eq!(removed_identities(&w), vec![user.to_string()]);
    assert!(!w.voice.has_heartbeat(user, lounge.id));
    assert!(drain(&mut events).iter().any(|event| matches!(
        event,
        Event::VoiceRemoved { user_id, reason: VoiceRemovalReason::AfkTimeout, .. } if *user_id == user
    )));
}

#[tokio::test]
async fn a_move_with_no_afk_channel_disconnects_instead() {
    let w = world("slimm-afk-no-channel").await;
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
    w.store.delete_channel(afk.id).await.unwrap();
    let start = Instant::now();
    let user = seat(&w, lounge.id, start).await;
    let mut events = w.hub.subscribe();

    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 2).await;
    assert_eq!(removed_identities(&w), vec![user.to_string()]);
    let seen = drain(&mut events);
    assert!(
        seen.iter()
            .any(|event| matches!(event, Event::VoiceRemoved { .. }))
    );
    assert!(
        !seen
            .iter()
            .any(|event| matches!(event, Event::VoiceMoved { .. }))
    );
}

#[tokio::test]
async fn nobody_is_acted_on_with_the_timeout_off_or_without_a_report() {
    let w = world("slimm-afk-off").await;
    let lounge = w.store.create_channel("lounge", "voice").await.unwrap();
    let start = Instant::now();
    seat(&w, lounge.id, start).await;
    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 600).await;
    assert!(removed_identities(&w).is_empty(), "off by default");

    settle(
        &w,
        AfkSettings {
            timeout_minutes: 1,
            action: AfkAction::Disconnect,
            channel_id: None,
        },
    )
    .await;
    let quiet_client = UserId::generate();
    w.voice
        .record_heartbeat_at_for_test(quiet_client, lounge.id, start);
    w.recorder.seat_in(
        &slimm_server::voice::room_for_channel(lounge.id),
        &[quiet_client],
    );
    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 600).await;
    assert!(
        !removed_identities(&w).contains(&quiet_client.to_string()),
        "a client that never reported speech is never judged silent"
    );
}

#[tokio::test]
async fn a_timeout_turned_on_mid_call_counts_from_then_for_a_member_already_silent() {
    let w = world("slimm-afk-late-enable").await;
    let lounge = w.store.create_channel("lounge", "voice").await.unwrap();
    let start = Instant::now();
    let user = seat(&w, lounge.id, start).await;
    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 30).await;
    assert!(removed_identities(&w).is_empty());

    settle(
        &w,
        AfkSettings {
            timeout_minutes: 1,
            action: AfkAction::Disconnect,
            channel_id: None,
        },
    )
    .await;
    let enabled = start + MINUTE * 30;
    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, enabled + MINUTE).await;
    assert!(
        removed_identities(&w).is_empty(),
        "a full timeout has not passed since it was switched on"
    );
    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, enabled + MINUTE * 2).await;
    assert_eq!(removed_identities(&w), vec![user.to_string()]);
}

#[tokio::test]
async fn sharing_a_screen_is_not_being_idle() {
    let w = world("slimm-afk-sharing").await;
    let lounge = w.store.create_channel("lounge", "voice").await.unwrap();
    settle(
        &w,
        AfkSettings {
            timeout_minutes: 1,
            action: AfkAction::Disconnect,
            channel_id: None,
        },
    )
    .await;
    let start = Instant::now();
    let user = seat(&w, lounge.id, start).await;
    w.recorder.seat_in_listing(
        &slimm_server::voice::room_for_channel(lounge.id),
        vec![json!({
            "identity": user.to_string(),
            "sid": format!("PA_{user}"),
            "tracks": [{ "source": "SCREEN_SHARE", "type": "VIDEO" }],
        })],
    );
    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 2).await;
    assert!(removed_identities(&w).is_empty());
    slimm_server::afk_pass_at(
        &w.store,
        &w.voice,
        &w.hub,
        start + MINUTE * 2 + Duration::from_secs(30),
    )
    .await;
    assert!(
        removed_identities(&w).is_empty(),
        "the clock restarted while sharing"
    );
}

#[tokio::test]
async fn members_in_the_afk_channel_are_never_swept() {
    let w = world("slimm-afk-inside").await;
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
    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 10).await;
    assert!(removed_identities(&w).is_empty());
}

#[tokio::test]
async fn the_afk_channel_mints_a_token_that_cannot_publish() {
    let w = world("slimm-afk-muted").await;
    let admin = w.root;
    let session = w.store.open_session(admin, "laptop").await.unwrap();
    let lounge = w.store.create_channel("lounge", "voice").await.unwrap();
    let afk = w.store.create_channel("afk", "voice").await.unwrap();
    settle(
        &w,
        AfkSettings {
            timeout_minutes: 5,
            action: AfkAction::Move,
            channel_id: Some(afk.id),
        },
    )
    .await;

    let can_publish = |channel: ChannelId| {
        let router = w.router.clone();
        let token = session.access_token.clone();
        async move {
            let response = router
                .oneshot(request(
                    "POST",
                    &format!("/channels/{channel}/voice/token"),
                    &token,
                    None,
                ))
                .await
                .unwrap();
            assert_eq!(response.status(), StatusCode::OK);
            let body = json_body(response).await;
            let jwt = body["token"].as_str().unwrap().to_owned();
            let payload = URL_SAFE_NO_PAD
                .decode(jwt.split('.').nth(1).unwrap())
                .unwrap();
            let claims: Value = serde_json::from_slice(&payload).unwrap();
            claims["video"]["canPublish"].as_bool().unwrap()
        }
    };
    assert!(
        can_publish(lounge.id).await,
        "an ordinary channel lets the admin speak"
    );
    assert!(
        !can_publish(afk.id).await,
        "nobody speaks in the AFK channel"
    );
}

#[tokio::test]
async fn the_settings_round_trip_and_reject_what_is_not_allowed() {
    let w = world("slimm-afk-http").await;
    let admin = w.root;
    let admin_session = w.store.open_session(admin, "laptop").await.unwrap();
    let member = w.store.create_user("nia", "Nia").await.unwrap();
    let member_session = w.store.open_session(member.id, "phone").await.unwrap();
    let text = w.store.create_channel("chat", "text").await.unwrap();
    let afk = w.store.create_channel("afk", "voice").await.unwrap();

    let patch = |token: String, body: Value| {
        let router = w.router.clone();
        async move {
            router
                .oneshot(request("PATCH", "/space/afk", &token, Some(body)))
                .await
                .unwrap()
        }
    };
    let good = json!({"timeout_minutes": 15, "action": "move", "channel_id": afk.id.to_string()});
    let response = patch(admin_session.access_token.clone(), good.clone()).await;
    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(json_body(response).await, good);
    let read = w
        .router
        .clone()
        .oneshot(request(
            "GET",
            "/space/afk",
            &admin_session.access_token,
            None,
        ))
        .await
        .unwrap();
    assert_eq!(json_body(read).await, good);

    for bad in [
        json!({"timeout_minutes": -1, "action": "move", "channel_id": null}),
        json!({"timeout_minutes": 241, "action": "move", "channel_id": null}),
        json!({"timeout_minutes": 5, "action": "kick", "channel_id": null}),
        json!({"timeout_minutes": 5, "action": "move", "channel_id": text.id.to_string()}),
    ] {
        let response = patch(admin_session.access_token.clone(), bad.clone()).await;
        assert_eq!(response.status(), StatusCode::BAD_REQUEST, "{bad}");
    }
    let response = patch(member_session.access_token.clone(), good).await;
    assert_eq!(response.status(), StatusCode::FORBIDDEN);
    let response = w
        .router
        .clone()
        .oneshot(request(
            "GET",
            "/space/afk",
            &member_session.access_token,
            None,
        ))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn a_speaking_report_starts_tracking_and_ignores_a_caller_with_no_call() {
    let w = world("slimm-afk-report").await;
    let user = w.root;
    let session = w.store.open_session(user, "laptop").await.unwrap();
    let lounge = w.store.create_channel("lounge", "voice").await.unwrap();
    let report = |speaking: bool| {
        let router = w.router.clone();
        let token = session.access_token.clone();
        let uri = format!("/channels/{}/voice/speaking", lounge.id);
        async move {
            router
                .oneshot(request(
                    "POST",
                    &uri,
                    &token,
                    Some(json!({ "speaking": speaking })),
                ))
                .await
                .unwrap()
                .status()
        }
    };
    assert_eq!(report(false).await, StatusCode::NO_CONTENT);
    assert!(
        w.voice.afk().tracked().is_empty(),
        "no call on record, nothing tracked"
    );

    w.voice
        .record_heartbeat_at_for_test(user, lounge.id, Instant::now());
    assert_eq!(report(false).await, StatusCode::NO_CONTENT);
    assert_eq!(w.voice.afk().tracked().len(), 1);
}

#[tokio::test]
async fn a_removal_the_sfu_refuses_is_tried_again_on_the_next_pass() {
    let w = world("slimm-afk-retry").await;
    let lounge = w.store.create_channel("lounge", "voice").await.unwrap();
    settle(
        &w,
        AfkSettings {
            timeout_minutes: 1,
            action: AfkAction::Disconnect,
            channel_id: None,
        },
    )
    .await;
    let start = Instant::now();
    let user = seat(&w, lounge.id, start).await;

    w.recorder.fail_removals(true);
    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 2).await;
    assert!(w.voice.has_heartbeat(user, lounge.id));
    assert_eq!(w.voice.afk().tracked().len(), 1);

    w.recorder.fail_removals(false);
    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 2).await;
    assert_eq!(removed_identities(&w), vec![user.to_string()]);
}

#[tokio::test]
async fn rejoining_a_call_starts_the_silence_clock_over() {
    let w = world("slimm-afk-rejoin").await;
    let user = w.root;
    let session = w.store.open_session(user, "laptop").await.unwrap();
    let lounge = w.store.create_channel("lounge", "voice").await.unwrap();
    let long_ago = Instant::now() - MINUTE * 9;
    w.voice
        .record_heartbeat_at_for_test(user, lounge.id, long_ago);
    w.voice.afk().report_at(user, lounge.id, false, long_ago);
    w.voice.forget_heartbeat_reporting_removed(user, lounge.id);

    let uri = format!("/channels/{}/voice/heartbeat", lounge.id);
    let back = w
        .router
        .clone()
        .oneshot(request("POST", &uri, &session.access_token, None))
        .await
        .unwrap();
    assert_eq!(back.status(), StatusCode::NO_CONTENT);

    let (.., spoke) = w.voice.afk().tracked().pop().unwrap();
    assert!(spoke > long_ago + MINUTE, "the old silence was kept");
}
