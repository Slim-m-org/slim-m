// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A Space that forbids encrypted calls: the next call is a normal one that says why, a running
//! one is left alone, and what needs the server's ears is refused in an encrypted one.

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::config::EncryptedCalls;

use crate::support;
use support::call_audio_world::Rig;
use support::encrypted_world::{EncryptedWorld, NEW_APP, OLD_APP};

#[tokio::test]
async fn a_forbidden_call_is_normal_and_both_sides_are_told_why() {
    let world = EncryptedWorld::start(EncryptedCalls::Direct).await;
    world.forbids(false).await;
    let mode = format!("/channels/{}/voice/encryption", world.dm);
    let (_, before) = world.asks(&world.ann, "GET", &mode, None).await;
    assert_eq!(
        before,
        json!({ "encrypted": false, "normal_because": "space", "running": false })
    );
    let anns = world.joins(&world.ann, &world.dm, NEW_APP).await;
    let bens = world.joins(&world.ben, &world.dm, OLD_APP).await;
    assert_eq!(anns["normal_because"], "space");
    assert_eq!(anns, bens);
}

#[tokio::test]
async fn the_setting_is_for_the_next_call_in_both_directions() {
    let world = EncryptedWorld::start(EncryptedCalls::Direct).await;
    let first = world.joins(&world.ann, &world.dm, NEW_APP).await;
    world.forbids(false).await;
    assert_eq!(world.joins(&world.ben, &world.dm, NEW_APP).await, first);
    assert_eq!(first["encrypted"], true);
    world.leaves(&world.ann, &world.dm).await;
    world.leaves(&world.ben, &world.dm).await;

    let second = world.joins(&world.ann, &world.dm, NEW_APP).await;
    assert_eq!(second["normal_because"], "space");
    world.forbids(true).await;
    assert_eq!(world.joins(&world.ben, &world.dm, NEW_APP).await, second);
    world.leaves(&world.ann, &world.dm).await;
    world.leaves(&world.ben, &world.dm).await;
    let third = world.joins(&world.ann, &world.dm, NEW_APP).await;
    assert_eq!(third["encrypted"], true);
}

#[tokio::test]
async fn a_channel_keeps_its_own_setting_while_the_space_forbids() {
    let world = EncryptedWorld::start(EncryptedCalls::All).await;
    let lounge = world.voice_channel("lounge").await;
    let id = lounge["id"].as_str().unwrap();
    world.forbids(false).await;
    let call = world.joins(&world.ann, id, OLD_APP).await;
    assert_eq!(call["normal_because"], "space");
    world.leaves(&world.ann, id).await;

    let den = world.voice_channel("den").await;
    assert_eq!(den["call_encrypted"], false);
    let den = format!("/channels/{}", den["id"].as_str().unwrap());
    let on = json!({ "call_encrypted": true });
    let (status, _) = world
        .asks(&world.admin, "PATCH", &den, Some(on.clone()))
        .await;
    assert_eq!(status, StatusCode::CONFLICT);
    // A form that sends back what stands is no change.
    let uri = format!("/channels/{id}");
    let (status, body) = world.asks(&world.admin, "PATCH", &uri, Some(on)).await;
    assert!(status.is_success(), "{body}");

    world.forbids(true).await;
    let call = world.joins(&world.ann, id, NEW_APP).await;
    assert_eq!(call["encrypted"], true);
}

#[tokio::test]
async fn only_somebody_who_manages_the_space_may_and_it_is_on_record() {
    let world = EncryptedWorld::start(EncryptedCalls::Direct).await;
    let forbid = json!({ "allowed": false });
    let uri = "/space/encrypted-calls";
    let (status, _) = world.asks(&world.ann, "PATCH", uri, Some(forbid)).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(
        world.asks(&world.ann, "GET", uri, None).await.0,
        StatusCode::FORBIDDEN
    );
    let (_, body) = world.asks(&world.admin, "GET", uri, None).await;
    assert_eq!(body, json!({ "allowed": true, "available": "direct" }));

    world.forbids(false).await;
    let (_, log) = world
        .asks(&world.admin, "GET", "/space/audit-log", None)
        .await;
    assert!(log.to_string().contains("space.encrypted_calls"), "{log}");
}

/// Captions, transcripts and modules all come through the server's own ear.
#[tokio::test]
async fn nothing_listens_in_an_encrypted_call() {
    let rig = Rig::start("slimm-encrypted-no-ears", 1).await;
    rig.state.voice.begin_call(rig.channel, None);
    rig.join(&rig.people[0]).await;
    let (status, body) = rig.ask(&rig.people[0]).await;
    assert_eq!(status, StatusCode::CONFLICT, "{body}");
    assert_eq!(body["code"], "call_is_encrypted");
    let shown = rig.status(&rig.people[0]).await;
    assert_eq!(shown["startable"], json!([]), "{shown}");
}

/// The last line of defence: whatever asks, no token for the server's own ears or mouth is made.
#[tokio::test]
async fn the_server_gets_no_token_of_its_own_for_an_encrypted_call() {
    let world = EncryptedWorld::start(EncryptedCalls::Direct).await;
    let channel = slimm_server::ids::ChannelId(world.dm.parse().unwrap());
    let voice = &world.state.voice;
    let id = uuid::Uuid::now_v7();
    assert!(voice.mint_listener(channel, id, None).is_ok());
    world.joins(&world.ann, &world.dm, NEW_APP).await;
    assert!(voice.mint_listener(channel, id, None).is_err());
    assert!(
        voice
            .mint_speaker(channel, world.ann.id, "Ann", None)
            .is_err()
    );
}
