// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who is in every voice channel, in one answer and by the rules of the one-channel read.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::permissions::Permissions;
use slimm_server::voice::VoiceService;
use tower::ServiceExt;

use super::voice_roster::{app, member, spawn_room_service, voice_at};
use crate::support;
use support::app::{json_body, request_bare as request};

async fn read(app: &axum::Router, token: &str) -> (StatusCode, Value) {
    let ask = request("GET", "/voice/rosters", Some(token));
    let response = app.clone().oneshot(ask).await.unwrap();
    (response.status(), json_body(response).await)
}

#[tokio::test]
async fn one_answer_lists_every_voice_channel_the_caller_may_see() {
    let (store, _guard) = support::new_store("slimm-voice-rosters").await;
    let everyone = store
        .create_role("everyone", Permissions::VIEW_CHANNEL, true)
        .await
        .unwrap();
    let (token, _) = member(&store, "alice").await;
    let (_, bob) = member(&store, "bob").await;
    let lounge = store.create_channel("lounge", "voice").await.unwrap().id;
    let den = store.create_channel("den", "voice").await.unwrap().id;
    store.create_channel("general", "text").await.unwrap();
    let hidden = store.create_channel("officers", "voice").await.unwrap().id;
    store
        .set_role_overwrite(
            hidden,
            everyone,
            Permissions::NONE,
            Permissions::VIEW_CHANNEL,
        )
        .await
        .unwrap();
    let sfu = spawn_room_service(json!([{ "identity": bob, "name": "bob" }])).await;
    let app = app(store, voice_at(&sfu));

    let (status, body) = read(&app, &token).await;

    assert_eq!(status, StatusCode::OK, "{body}");
    let channels = body["channels"].as_array().unwrap();
    let mut listed: Vec<&str> = channels
        .iter()
        .map(|c| c["channel_id"].as_str().unwrap())
        .collect();
    listed.sort_unstable();
    let mut wanted = [lounge.to_string(), den.to_string()];
    wanted.sort_unstable();
    assert_eq!(listed, wanted);
    for channel in channels {
        assert_eq!(channel["participants"][0]["user_id"], *bob, "{channel}");
        assert_eq!(channel["participants"][0]["this_device"], false);
        assert!(channel["call_age_ms"].is_null() || channel["call_age_ms"].is_i64());
    }
}

/// An empty list would read as an empty room, so a room that could not be asked about is left out.
#[tokio::test]
async fn a_room_the_sfu_cannot_answer_for_is_left_out() {
    let (store, _guard) = support::new_store("slimm-voice-rosters-away").await;
    store
        .create_role("everyone", Permissions::VIEW_CHANNEL, true)
        .await
        .unwrap();
    let (token, _) = member(&store, "alice").await;
    store.create_channel("lounge", "voice").await.unwrap();
    let app = app(store, voice_at("http://127.0.0.1:1"));

    let (status, body) = read(&app, &token).await;

    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["channels"], json!([]));
}

#[tokio::test]
async fn a_server_without_voice_says_so() {
    let (store, _guard) = support::new_store("slimm-voice-rosters-none").await;
    let (token, _) = member(&store, "alice").await;
    let app = app(store, VoiceService::disabled());

    let (status, _) = read(&app, &token).await;

    assert_eq!(status, StatusCode::NOT_IMPLEMENTED);
}
