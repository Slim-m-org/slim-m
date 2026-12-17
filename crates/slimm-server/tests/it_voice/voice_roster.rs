// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reading who is in a channel's voice room without having joined it.
//!
//! `mintVoiceToken`'s tests (`tests/it_voice/voice.rs`) can drive a real 200 without a
//! reachable SFU, because minting is pure local signing. Listing participants
//! is a genuine round trip, so this file stands up a stand-in LiveKit room
//! service the same way `push_endpoints.rs` stands up a stand-in relay, and
//! drives the real handler against it.

use axum::body::Body;
use axum::extract::State;
use axum::http::{Request, StatusCode};
use axum::routing::post;
use axum::{Json, Router};
use serde_json::{Value, json};
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::{Store, VoiceEventKind};
use slimm_server::voice::VoiceService;
use tokio::net::TcpListener;
use tower::ServiceExt;

use crate::support;
use support::app::{json_body, request_bare as request};

fn app(store: Store, voice: VoiceService) -> Router {
    support::app::builder(store).voice(voice).router()
}

fn patch_request(uri: &str, token: &str, body: Value) -> Request<Body> {
    Request::builder()
        .method("PATCH")
        .uri(uri)
        .header("authorization", format!("Bearer {token}"))
        .header("content-type", "application/json")
        .body(Body::from(body.to_string()))
        .unwrap()
}

/// A member with a session, built through the store: these tests are about
/// the roster route, not the registration route.
async fn member(store: &Store, username: &str) -> (String, String) {
    let account = store
        .create_account(username, username, "not-a-real-hash")
        .await
        .unwrap();
    store.bootstrap_deployment(account.id).await.unwrap();
    let access = store
        .open_session(account.id, "cli")
        .await
        .unwrap()
        .access_token;
    (access, account.id.to_string())
}

/// Answers every `ListParticipants` call with a fixed body, so the shape and
/// filtering logic get exercised against a real, if canned, response.
async fn spawn_room_service(participants: Value) -> String {
    async fn answer(State(body): State<Value>) -> Json<Value> {
        Json(body)
    }
    let router = Router::new()
        .route("/twirp/livekit.RoomService/ListParticipants", post(answer))
        .with_state(json!({ "participants": participants }));
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        axum::serve(listener, router).await.unwrap();
    });
    format!("http://{addr}")
}

/// A loopback address nothing can be listening on: connecting to it fails
/// fast and locally, with no DNS lookup and no dependence on outbound network
/// access, unlike pointing at a real unreachable hostname would.
///
/// A privileged port rather than a freed ephemeral one. This used to bind
/// port zero, read the address back and drop the listener, which left a port
/// that merely happened to be free: the operating system is then free to hand
/// that same port to the next mock room service this suite starts, and the
/// unreachable SFU becomes reachable. That is a race, it needs no unusual
/// timing to lose, and it was losing about one full `cargo test --all` in
/// three. Binding below 1024 needs a capability no test process has, so
/// nothing here can take this one.
fn unreachable_url() -> String {
    "http://127.0.0.1:1".to_owned()
}

fn voice_at(url: &str) -> VoiceService {
    VoiceService::for_test(url, "APItestkey", "a-test-secret-of-at-least-32-characters")
}

#[tokio::test]
async fn seeing_the_channel_is_what_the_roster_needs() {
    let (store, _guard) = support::new_store("slimm-voice-roster-test").await;
    store
        .create_role("everyone", Permissions::NONE, true)
        .await
        .unwrap();
    let channel = store.create_channel("general", "voice").await.unwrap();
    let voice = voice_at(&spawn_room_service(json!([])).await);
    let app = app(store.clone(), voice);
    let (token, _) = member(&store, "alice").await;

    let response = app
        .oneshot(request(
            "GET",
            &format!("/channels/{}/voice/roster", channel.id),
            Some(&token),
        ))
        .await
        .unwrap();
    assert_eq!(
        response.status(),
        StatusCode::FORBIDDEN,
        "seeing who is in a room requires seeing the channel at all"
    );
}

#[tokio::test]
async fn a_channel_that_does_not_exist_refuses_like_one_you_cannot_view() {
    let (store, _guard) = support::new_store("slimm-voice-roster-test").await;
    store
        .create_role("everyone", Permissions::VIEW_CHANNEL, true)
        .await
        .unwrap();
    store.create_channel("general", "voice").await.unwrap();
    let voice = voice_at(&spawn_room_service(json!([])).await);
    let app = app(store.clone(), voice);
    let (token, _) = member(&store, "alice").await;

    let response = app
        .oneshot(request(
            "GET",
            &format!("/channels/{}/voice/roster", uuid::Uuid::now_v7()),
            Some(&token),
        ))
        .await
        .unwrap();
    assert_eq!(
        response.status(),
        StatusCode::FORBIDDEN,
        "a nonexistent channel must not be distinguishable from a forbidden one"
    );
}

#[tokio::test]
async fn the_roster_requires_authentication() {
    let (store, _guard) = support::new_store("slimm-voice-roster-test").await;
    let channel = store.create_channel("general", "voice").await.unwrap();
    let voice = voice_at(&spawn_room_service(json!([])).await);
    let app = app(store, voice);

    let response = app
        .oneshot(request(
            "GET",
            &format!("/channels/{}/voice/roster", channel.id),
            None,
        ))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn a_text_only_deployment_says_so_instead_of_pretending() {
    let (store, _guard) = support::new_store("slimm-voice-roster-test").await;
    store
        .create_role("everyone", Permissions::VIEW_CHANNEL, true)
        .await
        .unwrap();
    let channel = store.create_channel("general", "voice").await.unwrap();
    // No SFU configured, which is a supported way to run this.
    let app = app(store.clone(), VoiceService::disabled());
    let (token, _) = member(&store, "alice").await;

    let response = app
        .oneshot(request(
            "GET",
            &format!("/channels/{}/voice/roster", channel.id),
            Some(&token),
        ))
        .await
        .unwrap();
    assert_eq!(
        response.status(),
        StatusCode::NOT_IMPLEMENTED,
        "a client should hide the roster, not retry it forever"
    );
    assert_eq!(
        json_body(response).await["error"],
        "this server has no voice configured"
    );
}

#[tokio::test]
async fn an_unreachable_sfu_answers_service_unavailable_not_an_empty_room() {
    let (store, _guard) = support::new_store("slimm-voice-roster-test").await;
    store
        .create_role("everyone", Permissions::VIEW_CHANNEL, true)
        .await
        .unwrap();
    let channel = store.create_channel("general", "voice").await.unwrap();
    let voice = voice_at(&unreachable_url());
    let app = app(store.clone(), voice);
    let (token, _) = member(&store, "alice").await;

    let response = app
        .oneshot(request(
            "GET",
            &format!("/channels/{}/voice/roster", channel.id),
            Some(&token),
        ))
        .await
        .unwrap();
    assert_eq!(
        response.status(),
        StatusCode::SERVICE_UNAVAILABLE,
        "an unreachable SFU is not the same claim as a room with nobody in it"
    );
}

#[tokio::test]
async fn a_room_nobody_has_joined_yet_is_an_empty_list() {
    let (store, _guard) = support::new_store("slimm-voice-roster-test").await;
    store
        .create_role("everyone", Permissions::VIEW_CHANNEL, true)
        .await
        .unwrap();
    let channel = store.create_channel("general", "voice").await.unwrap();
    let voice = voice_at(&spawn_room_service(json!([])).await);
    let app = app(store.clone(), voice);
    let (token, _) = member(&store, "alice").await;

    let response = app
        .oneshot(request(
            "GET",
            &format!("/channels/{}/voice/roster", channel.id),
            Some(&token),
        ))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(json_body(response).await["participants"], json!([]));
}

/// The security property this whole route exists to get right: a participant
/// who chose appear-offline must not become visible through the preview shown
/// before joining, even though the SFU itself does report them as connected.
#[tokio::test]
async fn a_hidden_participant_is_omitted_from_everyone_elses_roster_but_their_own() {
    let (store, _guard) = support::new_store("slimm-voice-roster-test").await;
    store
        .create_role("everyone", Permissions::VIEW_CHANNEL, true)
        .await
        .unwrap();
    let channel = store.create_channel("general", "voice").await.unwrap();
    let (alice_token, _) = member(&store, "alice").await;
    let (bob_token, bob_id) = member(&store, "bob").await;
    let (carol_token, carol_id) = member(&store, "carol").await;

    let voice = voice_at(
        &spawn_room_service(json!([
            { "identity": bob_id, "name": "bob" },
            { "identity": carol_id, "name": "carol" },
        ]))
        .await,
    );
    let app = app(store.clone(), voice);

    let hide = app
        .clone()
        .oneshot(patch_request(
            "/presence",
            &bob_token,
            json!({ "visibility": "hidden" }),
        ))
        .await
        .unwrap();
    assert_eq!(hide.status(), StatusCode::OK);

    let alice_view = json_body(
        app.clone()
            .oneshot(request(
                "GET",
                &format!("/channels/{}/voice/roster", channel.id),
                Some(&alice_token),
            ))
            .await
            .unwrap(),
    )
    .await;
    let alice_names: Vec<&str> = alice_view["participants"]
        .as_array()
        .unwrap()
        .iter()
        .map(|p| p["display_name"].as_str().unwrap())
        .collect();
    assert_eq!(
        alice_names,
        vec!["carol"],
        "a third party never sees a hidden participant in the preview"
    );

    let bob_view = json_body(
        app.clone()
            .oneshot(request(
                "GET",
                &format!("/channels/{}/voice/roster", channel.id),
                Some(&bob_token),
            ))
            .await
            .unwrap(),
    )
    .await;
    let mut bob_names: Vec<&str> = bob_view["participants"]
        .as_array()
        .unwrap()
        .iter()
        .map(|p| p["display_name"].as_str().unwrap())
        .collect();
    bob_names.sort_unstable();
    assert_eq!(
        bob_names,
        vec!["bob", "carol"],
        "a hidden user still sees their own true presence, same as everywhere else"
    );

    let carol_view = json_body(
        app.oneshot(request(
            "GET",
            &format!("/channels/{}/voice/roster", channel.id),
            Some(&carol_token),
        ))
        .await
        .unwrap(),
    )
    .await;
    let carol_names: Vec<&str> = carol_view["participants"]
        .as_array()
        .unwrap()
        .iter()
        .map(|p| p["display_name"].as_str().unwrap())
        .collect();
    assert_eq!(carol_names, vec!["carol"], "unaffected by bob's choice");
}

#[tokio::test]
async fn the_roster_reports_the_call_age_from_the_earliest_listed_join() {
    let (store, _guard) = support::new_store("slimm-voice-roster-test").await;
    store
        .create_role("everyone", Permissions::VIEW_CHANNEL, true)
        .await
        .unwrap();
    let channel = store.create_channel("general", "voice").await.unwrap();
    let (token, alice_id) = member(&store, "alice").await;
    let (_, bob_id) = member(&store, "bob").await;
    let now_ms = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64;
    let voice = voice_at(
        &spawn_room_service(json!([
            { "identity": bob_id, "name": "bob", "joinedAtMs": (now_ms - 60_000).to_string() },
            { "identity": alice_id, "name": "alice", "joinedAtMs": (now_ms - 7_000).to_string() },
        ]))
        .await,
    );
    let app = app(store.clone(), voice);

    let response = app
        .oneshot(request(
            "GET",
            &format!("/channels/{}/voice/roster", channel.id),
            Some(&token),
        ))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    let age = json_body(response).await["call_age_ms"].as_i64().unwrap();
    assert!(
        (60_000..70_000).contains(&age),
        "the age is the earliest join's, not the viewer's own: {age}"
    );
}

/// The roster as one viewer reads it, with the room service listing `listed` as connected.
async fn call_age_for(store: &Store, channel: ChannelId, token: &str, listed: Value) -> i64 {
    let app = app(store.clone(), voice_at(&spawn_room_service(listed).await));
    let response = app
        .oneshot(request(
            "GET",
            &format!("/channels/{channel}/voice/roster"),
            Some(token),
        ))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    json_body(response).await["call_age_ms"].as_i64().unwrap()
}

#[tokio::test]
async fn the_call_age_survives_the_starter_leaving_and_rejoining() {
    let (store, _guard) = support::new_store("slimm-voice-roster-test").await;
    store
        .create_role("everyone", Permissions::VIEW_CHANNEL, true)
        .await
        .unwrap();
    let channel = store.create_channel("general", "voice").await.unwrap();
    let (ivo_token, ivo_id) = member(&store, "ivo").await;
    let (juno_token, juno_id) = member(&store, "juno").await;
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64;
    let minutes = |m: i64| now - m * 60_000;
    let record = |at: i64, who: &str, kind: VoiceEventKind| {
        store.record_voice_event(channel.id, UserId(who.parse().unwrap()), kind, at)
    };
    record(minutes(6), &ivo_id, VoiceEventKind::Joined)
        .await
        .unwrap();
    record(minutes(5), &juno_id, VoiceEventKind::Joined)
        .await
        .unwrap();
    record(minutes(2), &ivo_id, VoiceEventKind::Left)
        .await
        .unwrap();
    record(minutes(1), &ivo_id, VoiceEventKind::Joined)
        .await
        .unwrap();
    let listed = json!([
        { "identity": juno_id, "name": "juno", "joinedAtMs": minutes(5).to_string() },
        { "identity": ivo_id, "name": "ivo", "joinedAtMs": minutes(1).to_string() },
    ]);

    let as_ivo = call_age_for(&store, channel.id, &ivo_token, listed.clone()).await;
    let as_juno = call_age_for(&store, channel.id, &juno_token, listed).await;
    assert!(
        (360_000..370_000).contains(&as_ivo),
        "the call began six minutes ago, whoever is still in it: {as_ivo}"
    );
    assert!(
        as_ivo.abs_diff(as_juno) < 5_000,
        "both read the same age: {as_ivo} vs {as_juno}"
    );
}

#[tokio::test]
async fn an_empty_room_has_no_call_age() {
    let (store, _guard) = support::new_store("slimm-voice-roster-test").await;
    store
        .create_role("everyone", Permissions::VIEW_CHANNEL, true)
        .await
        .unwrap();
    let channel = store.create_channel("general", "voice").await.unwrap();
    let voice = voice_at(&spawn_room_service(json!([])).await);
    let app = app(store.clone(), voice);
    let (token, _) = member(&store, "alice").await;
    let response = app
        .oneshot(request(
            "GET",
            &format!("/channels/{}/voice/roster", channel.id),
            Some(&token),
        ))
        .await
        .unwrap();
    assert!(json_body(response).await["call_age_ms"].is_null());
}

#[tokio::test]
async fn only_the_asking_devices_own_connection_is_marked_this_device() {
    let (store, _guard) = support::new_store("slimm-voice-roster-test").await;
    store
        .create_role("everyone", Permissions::VIEW_CHANNEL, true)
        .await
        .unwrap();
    let channel = store.create_channel("general", "voice").await.unwrap();
    let account = store
        .create_account("alice", "alice", "not-a-real-hash")
        .await
        .unwrap();
    store.bootstrap_deployment(account.id).await.unwrap();
    let laptop = store.open_session(account.id, "laptop").await.unwrap();
    let phone = store.open_session(account.id, "phone").await.unwrap();
    let (_, bob_id) = member(&store, "bob").await;
    let device = slimm_server::voice::DEVICE_ATTRIBUTE;
    let laptop_tag = voice_at(&unreachable_url())
        .device_tag(channel.id, laptop.device_id)
        .unwrap();
    let voice = voice_at(
        &spawn_room_service(json!([
            { "identity": account.id.to_string(), "name": "alice on the laptop",
              "attributes": { (device): laptop_tag } },
            // A call joined before device tags still shows the raw id.
            { "identity": account.id.to_string(), "name": "alice on the phone",
              "attributes": { (device): phone.device_id.to_string() } },
            { "identity": bob_id, "name": "bob",
              "attributes": { (device): laptop_tag } },
        ]))
        .await,
    );
    let app = app(store.clone(), voice);

    let marks = |token: String| {
        let app = app.clone();
        let uri = format!("/channels/{}/voice/roster", channel.id);
        async move {
            let response = app
                .oneshot(request("GET", &uri, Some(&token)))
                .await
                .unwrap();
            assert_eq!(response.status(), StatusCode::OK);
            json_body(response).await["participants"]
                .as_array()
                .unwrap()
                .iter()
                .map(|p| {
                    (
                        p["display_name"].as_str().unwrap().to_owned(),
                        p["this_device"].as_bool().unwrap(),
                    )
                })
                .collect::<Vec<_>>()
        }
    };
    let shown = |laptop: bool, phone: bool| {
        vec![
            ("alice on the laptop".to_owned(), laptop),
            ("alice on the phone".to_owned(), phone),
            ("bob".to_owned(), false),
        ]
    };
    assert_eq!(
        marks(laptop.access_token.clone()).await,
        shown(true, false),
        "the laptop's own connection is marked, and nobody else's ever is"
    );
    assert_eq!(
        marks(phone.access_token.clone()).await,
        shown(false, true),
        "seen from the phone, the laptop's connection is another device"
    );
}
