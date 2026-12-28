// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a call is (decision 0171): settled when it begins, told to everybody in it, and closed to
//! apps and bots that cannot take part in an encrypted one.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::config::EncryptedCalls;
use slimm_server::ids::ChannelId;

use crate::support;
use support::encrypted_world::{EncryptedWorld, NEW_APP, OLD_APP};
use support::ws::read_frame_of_type;

const AGREED: &str = "?encryption=1&not_encrypted=true";

fn refused_with(answer: (StatusCode, Value), code: &str) {
    assert_eq!(answer.0, StatusCode::CONFLICT, "{}", answer.1);
    assert_eq!(answer.1["code"], code, "{}", answer.1);
}

/// The default: nothing in any answer tells that this server knows of encrypted calls.
#[tokio::test]
async fn switched_off_a_server_answers_as_before() {
    let world = EncryptedWorld::start(EncryptedCalls::Off).await;
    let (status, body) = world.token(&world.ann, &world.dm, NEW_APP).await;
    assert_eq!(status, StatusCode::OK);
    assert!(body.get("call").is_none(), "{body}");
    assert_eq!(
        world.token(&world.ben, &world.dm, OLD_APP).await.0,
        StatusCode::OK
    );

    let mode = format!("/channels/{}/voice/encryption", world.dm);
    let (status, _) = world.asks(&world.ann, "GET", &mode, None).await;
    assert_eq!(status, StatusCode::NOT_IMPLEMENTED);
    let forbid = Some(json!({ "allowed": false }));
    let (status, _) = world
        .asks(&world.admin, "PATCH", "/space/encrypted-calls", forbid)
        .await;
    assert_eq!(status, StatusCode::NOT_IMPLEMENTED);
    assert_eq!(world.voice_channel("lounge").await["call_encrypted"], false);
    let on = json!({ "name": "den", "kind": "voice", "call_encrypted": true });
    assert_eq!(world.creates(on).await.0, StatusCode::NOT_IMPLEMENTED);
    let channel = ChannelId(world.dm.parse().unwrap());
    assert!(world.state.voice.running_call(channel).is_none());
}

#[tokio::test]
async fn a_direct_call_between_new_apps_is_encrypted_and_one_call_for_both() {
    let world = EncryptedWorld::start(EncryptedCalls::Direct).await;
    let anns = world.joins(&world.ann, &world.dm, NEW_APP).await;
    assert_eq!(anns["encrypted"], true);
    assert!(anns.get("normal_because").is_none());
    let bens = world.joins(&world.ben, &world.dm, NEW_APP).await;
    assert_eq!(anns, bens);
}

#[tokio::test]
async fn an_old_app_is_kept_out_and_the_caller_hears_it() {
    let world = EncryptedWorld::start(EncryptedCalls::Direct).await;
    let mut socket = world.socket(&world.ann).await;
    world.joins_with_card(&world.ann, &world.dm, 9).await;
    let answer = world.token(&world.ben, &world.dm, OLD_APP).await;
    refused_with(answer, "call_is_encrypted");
    let frame = read_frame_of_type(&mut socket, "call.kept_out").await;
    assert_eq!(frame["user_id"], world.ben.id.to_string());

    world.leaves(&world.ann, &world.dm).await;
    let next = world.joins(&world.ann, &world.dm, AGREED).await;
    assert_eq!(next["encrypted"], false);
    assert_eq!(next["normal_because"], "agreed");
    assert_eq!(world.joins(&world.ben, &world.dm, OLD_APP).await, next);
}

#[tokio::test]
async fn an_old_apps_own_direct_call_is_a_normal_one_and_says_so() {
    let world = EncryptedWorld::start(EncryptedCalls::Direct).await;
    let call = world.joins(&world.ann, &world.dm, OLD_APP).await;
    assert_eq!(call["normal_because"], "app");
    let mode = format!("/channels/{}/voice/encryption", world.dm);
    let (_, shown) = world.asks(&world.ben, "GET", &mode, None).await;
    assert_eq!(
        shown,
        json!({ "encrypted": false, "normal_because": "app", "running": true })
    );
    assert_eq!(world.joins(&world.ben, &world.dm, NEW_APP).await, call);
}

/// Agreeing to a call without counts for beginning one, never against the people in a running one.
#[tokio::test]
async fn nobody_can_make_a_running_call_a_normal_one() {
    let world = EncryptedWorld::start(EncryptedCalls::Direct).await;
    let call = world.joins(&world.ann, &world.dm, NEW_APP).await;
    assert_eq!(world.joins(&world.ben, &world.dm, AGREED).await, call);
}

#[tokio::test]
async fn the_ring_says_what_the_call_is() {
    for (app, encrypted) in [(NEW_APP, true), (AGREED, false)] {
        let world = EncryptedWorld::start(EncryptedCalls::Direct).await;
        let mut socket = world.socket(&world.ben).await;
        world.joins(&world.ann, &world.dm, app).await;
        let ring = format!("/channels/{}/voice/ring", world.dm);
        let (status, body) = world.asks(&world.ann, "POST", &ring, None).await;
        assert!(status.is_success(), "{body}");
        let frame = read_frame_of_type(&mut socket, "call.ringing").await;
        assert_eq!(frame["encrypted"], encrypted);
        let (_, listed) = world
            .asks(&world.ben, "GET", "/voice/rings/incoming", None)
            .await;
        assert_eq!(listed["rings"][0]["encrypted"], encrypted, "{listed}");
    }
}

#[tokio::test]
async fn a_bot_is_kept_out_of_an_encrypted_call_only() {
    let world = EncryptedWorld::start(EncryptedCalls::All).await;
    let bot = world.bot().await;
    let lounge = world.voice_channel("lounge").await;
    assert_eq!(lounge["call_encrypted"], true);
    let lounge = lounge["id"].as_str().unwrap();
    refused_with(world.token(&bot, lounge, OLD_APP).await, "bots_kept_out");
    refused_with(world.token(&bot, lounge, NEW_APP).await, "bots_kept_out");
    let channel = ChannelId(lounge.parse().unwrap());
    assert!(
        world.state.voice.running_call(channel).is_none(),
        "a refused bot began a call"
    );

    let normal = json!({ "name": "stage", "kind": "voice", "call_encrypted": false });
    let (_, stage) = world.creates(normal).await;
    let stage = stage["id"].as_str().unwrap();
    assert_eq!(world.token(&bot, stage, OLD_APP).await.0, StatusCode::OK);
}

/// With calls between two people only, a voice channel is as it always was.
#[tokio::test]
async fn voice_channels_wait_for_their_own_step() {
    let world = EncryptedWorld::start(EncryptedCalls::Direct).await;
    let lounge = world.voice_channel("lounge").await;
    assert_eq!(lounge["call_encrypted"], false);
    let lounge = lounge["id"].as_str().unwrap();
    let call = world.joins(&world.ann, lounge, OLD_APP).await;
    assert_eq!(call["normal_because"], "channel");
}

#[tokio::test]
async fn a_new_channel_is_encrypted_unless_every_call_is_written_down() {
    let world = EncryptedWorld::start(EncryptedCalls::All).await;
    assert_eq!(world.voice_channel("one").await["call_encrypted"], true);
    let (_, text) = world.creates(json!({ "name": "words" })).await;
    assert_eq!(text["call_encrypted"], false);
    let odd = json!({ "name": "odd", "call_encrypted": true });
    assert_eq!(world.creates(odd).await.0, StatusCode::BAD_REQUEST);

    world
        .state
        .store
        .set_call_transcription(slimm_server::store::TranscriptionMode::Always)
        .await
        .unwrap();
    assert_eq!(world.voice_channel("two").await["call_encrypted"], false);
}

/// The switch is for the next call; the running one keeps its lock, or its lack of one.
#[tokio::test]
async fn switching_a_channel_leaves_the_running_call_as_it_is() {
    let world = EncryptedWorld::start(EncryptedCalls::All).await;
    let lounge = world.voice_channel("lounge").await;
    let id = lounge["id"].as_str().unwrap();
    let before = world.joins(&world.ann, id, NEW_APP).await;
    let uri = format!("/channels/{id}");
    let off = Some(json!({ "call_encrypted": false }));
    let (status, body) = world.asks(&world.admin, "PATCH", &uri, off).await;
    assert!(status.is_success(), "{body}");
    assert_eq!(body["call_encrypted"], false);
    assert_eq!(world.joins(&world.ben, id, NEW_APP).await, before);

    world.leaves(&world.ann, id).await;
    world.leaves(&world.ben, id).await;
    let after = world.joins(&world.ben, id, NEW_APP).await;
    assert_eq!(after["normal_because"], "channel");
    assert_ne!(after["call_id"], before["call_id"]);
}

/// A restart must not let the next one in turn an encrypted call into a normal one, or back.
#[tokio::test]
async fn a_restart_keeps_what_a_call_is() {
    let world = EncryptedWorld::start(EncryptedCalls::Direct).await;
    let before = world.joins(&world.ann, &world.dm, NEW_APP).await;
    let kept = world.state.store.running_calls().await.unwrap();
    assert_eq!(kept.len(), 1);
    assert_eq!(kept[0].call_id.to_string(), before["call_id"]);
    assert!(kept[0].is_encrypted());
    let registry = slimm_server::voice::EncryptedCallRegistry::new(EncryptedCalls::Direct);
    let now = std::time::Instant::now();
    registry.resume(kept.clone(), now);
    let normal = Some(slimm_server::voice::NormalBecause::Agreed);
    let (call, is_new) = registry.begin(kept[0].channel_id, normal, false, now);
    assert!(!is_new && call == kept[0]);
}
