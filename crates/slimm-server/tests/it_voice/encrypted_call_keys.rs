// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Cards and sealed keys on their way through the server (docs/call-encryption.md, 5 and 6).

use axum::http::StatusCode;
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use ed25519_dalek::{Signature, VerifyingKey};
use serde_json::{Value, json};
use slimm_server::config::EncryptedCalls;
use slimm_server::voice::VOUCH_CONTEXT;

use crate::support;
use support::app::Account;
use support::call_cards::{card, sealed};
use support::encrypted_world::{EncryptedWorld, NEW_APP};
use support::ws::{assert_no_frame_of_type, read_frame_of_type};

async fn world() -> EncryptedWorld {
    EncryptedWorld::start(EncryptedCalls::Direct).await
}

async fn sends(
    world: &EncryptedWorld,
    who: &Account,
    from: &str,
    number: u32,
    to: &[(&str, u8)],
) -> (StatusCode, Value) {
    let keys: Vec<Value> = to
        .iter()
        .map(|(to, mark)| json!({ "to_card": to, "sealed": sealed(*mark) }))
        .collect();
    let body = json!({ "card_id": from, "number": number, "keys": keys });
    let uri = format!("/channels/{}/voice/keys", world.dm);
    world.asks(who, "POST", &uri, Some(body)).await
}

async fn kept(world: &EncryptedWorld, who: &Account, card: &str) -> (StatusCode, Value) {
    let uri = format!("/channels/{}/voice/keys?card_id={card}", world.dm);
    world.asks(who, "GET", &uri, None).await
}

#[tokio::test]
async fn the_server_vouches_for_a_card_with_the_key_apps_have_pinned() {
    let world = world().await;
    let (_, id, body) = world.joins_with_card(&world.ann, &world.dm, 9).await;
    let me = &body["people"][0];
    assert_eq!(me["card_id"], id.as_str());
    assert_eq!(me["user_id"], world.ann.id.to_string());
    let bytes = |field: &str| BASE64.decode(me[field].as_str().unwrap()).unwrap();
    let mut said = VOUCH_CONTEXT.to_vec();
    said.extend(bytes("card"));
    let identity = world.state.store.server_identity().await.unwrap();
    let vouch = Signature::from_slice(&bytes("vouch")).unwrap();
    VerifyingKey::from_bytes(&identity.public_key())
        .unwrap()
        .verify_strict(&said, &vouch)
        .unwrap();
}

#[tokio::test]
async fn a_card_must_be_the_members_own_for_this_call_and_from_somebody_in_it() {
    let world = world().await;
    let call = world.joins(&world.ann, &world.dm, NEW_APP).await;
    let call = call["call_id"].as_str().unwrap();
    let (ann, ben) = (world.ann.id.to_string(), world.ben.id.to_string());

    let (bens, _) = card(call, &world.dm, &ben, 9);
    assert_eq!(
        world.brings(&world.ann, &world.dm, &bens).await.0,
        StatusCode::BAD_REQUEST
    );
    let (status, _) = world.brings(&world.ben, &world.dm, &bens).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "not in the call");
    let (status, _) = world.brings(&world.admin, &world.dm, &bens).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "not in the conversation");

    let other = uuid::Uuid::now_v7().to_string();
    let (elsewhere, _) = card(call, &other, &ann, 9);
    assert_eq!(
        world.brings(&world.ann, &world.dm, &elsewhere).await.0,
        StatusCode::BAD_REQUEST
    );
    let (earlier, _) = card(&other, &world.dm, &ann, 9);
    let (status, body) = world.brings(&world.ann, &world.dm, &earlier).await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(body["code"], "call_is_over");
}

#[tokio::test]
async fn a_key_reaches_only_the_one_it_is_sealed_for() {
    let world = world().await;
    let (_, anns, _) = world.joins_with_card(&world.ann, &world.dm, 9).await;
    let mut for_ann = world.socket(&world.ann).await;
    let mut for_ben = world.socket(&world.ben).await;
    let mut for_admin = world.socket(&world.admin).await;
    let (_, bens, _) = world.joins_with_card(&world.ben, &world.dm, 10).await;
    let joined = read_frame_of_type(&mut for_ann, "call.card").await;
    assert_eq!(joined["card_id"], bens.as_str());

    let (status, body) = sends(&world, &world.ann, &anns, 1, &[(&bens, 7)]).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
    let frame = read_frame_of_type(&mut for_ben, "call.keys").await;
    assert_eq!(frame["from_card"], anns.as_str());
    assert_eq!(frame["to_card"], bens.as_str());
    assert_eq!(frame["number"], 1);
    assert_eq!(frame["sealed"], sealed(7));
    assert_no_frame_of_type(&mut for_ann, "call.keys").await;
    assert_no_frame_of_type(&mut for_admin, "call.keys").await;
    assert_no_frame_of_type(&mut for_admin, "call.card").await;

    let (_, his) = kept(&world, &world.ben, &bens).await;
    assert_eq!(his["keys"][0]["sealed"], sealed(7));
    let (_, hers) = kept(&world, &world.ann, &anns).await;
    assert_eq!(hers["keys"], json!([]));
    let (status, body) = kept(&world, &world.ann, &bens).await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(body["code"], "card_replaced");
}

#[tokio::test]
async fn nobody_sends_or_asks_under_another_card() {
    let world = world().await;
    let (_, anns, _) = world.joins_with_card(&world.ann, &world.dm, 9).await;
    let (_, bens, _) = world.joins_with_card(&world.ben, &world.dm, 10).await;
    let (status, _) = sends(&world, &world.ben, &anns, 5, &[(&bens, 1)]).await;
    assert_eq!(status, StatusCode::CONFLICT);
    let (status, _) = sends(&world, &world.admin, &anns, 5, &[(&bens, 1)]).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    for bad in [(0, bens.as_str()), (1, "ab")] {
        let (status, _) = sends(&world, &world.ann, &anns, bad.0, &[(bad.1, 1)]).await;
        assert_eq!(status, StatusCode::BAD_REQUEST);
    }
    sends(&world, &world.ann, &anns, 2, &[(&bens, 1)]).await;
    let (_, body) = sends(&world, &world.ann, &anns, 1, &[(&bens, 1)]).await;
    assert_eq!(body["code"], "key_is_old");
}

#[tokio::test]
async fn somebody_who_lacks_a_key_sees_it_by_number_and_can_ask() {
    let world = world().await;
    let (_, anns, _) = world.joins_with_card(&world.ann, &world.dm, 9).await;
    let (_, bens, _) = world.joins_with_card(&world.ben, &world.dm, 10).await;
    sends(&world, &world.ann, &anns, 3, &[(&bens, 1)]).await;
    let mut for_ann = world.socket(&world.ann).await;

    let beat = format!("/channels/{}/voice/heartbeat?card_id={bens}", world.dm);
    let (status, body) = world.asks(&world.ben, "POST", &beat, None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["known"], true);
    let numbers = body["numbers"].as_array().unwrap();
    assert!(numbers.contains(&json!({ "card_id": anns, "number": 3 })));

    let wants = json!({ "card_id": bens, "from_cards": [anns] });
    let wanted = format!("/channels/{}/voice/keys/wanted", world.dm);
    let (status, body) = world
        .asks(&world.ben, "POST", &wanted, Some(wants.clone()))
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["keys"][0]["from_card"], anns, "{body}");

    // A newer key that was not sealed for ben: only ann can help.
    sends(&world, &world.ann, &anns, 4, &[(&anns, 1)]).await;
    let (_, body) = world.asks(&world.ben, "POST", &wanted, Some(wants)).await;
    assert_eq!(body["keys"], json!([]));
    let frame = read_frame_of_type(&mut for_ann, "call.keys_wanted").await;
    assert_eq!(frame["from_card"], bens.as_str());
}

#[tokio::test]
async fn whoever_leaves_is_named_to_the_others_and_gets_nothing_more() {
    let world = world().await;
    let (_, anns, _) = world.joins_with_card(&world.ann, &world.dm, 9).await;
    let (_, bens, _) = world.joins_with_card(&world.ben, &world.dm, 10).await;
    let mut for_ann = world.socket(&world.ann).await;
    world.leaves(&world.ben, &world.dm).await;
    let frame = read_frame_of_type(&mut for_ann, "call.card_gone").await;
    assert_eq!(frame["card_id"], bens.as_str());

    let mut for_ben = world.socket(&world.ben).await;
    let (status, _) = sends(&world, &world.ann, &anns, 1, &[(&bens, 1)]).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_no_frame_of_type(&mut for_ben, "call.keys").await;
    assert_eq!(
        kept(&world, &world.ben, &bens).await.0,
        StatusCode::CONFLICT
    );
}

#[tokio::test]
async fn a_second_device_takes_the_place_and_the_first_is_told() {
    let world = world().await;
    let (_, first, _) = world.joins_with_card(&world.ann, &world.dm, 9).await;
    let mut for_ann = world.socket(&world.ann).await;
    let (_, second, body) = world.joins_with_card(&world.ann, &world.dm, 10).await;
    let frame = read_frame_of_type(&mut for_ann, "call.card").await;
    assert_eq!(frame["card_id"], second.as_str());
    assert_eq!(frame["replaces"], first.as_str());
    assert_eq!(body["people"].as_array().unwrap().len(), 1);
    assert_eq!(
        kept(&world, &world.ann, &first).await.1["code"],
        "card_replaced"
    );
    let beat = format!("/channels/{}/voice/heartbeat?card_id={first}", world.dm);
    let (_, pulse) = world.asks(&world.ann, "POST", &beat, None).await;
    assert_eq!(pulse["known"], false);
    assert_eq!(pulse["replaced"], true);
}

/// Blocking somebody ends their part in a direct call, and with it every key sealed for them.
#[tokio::test]
async fn somebody_removed_loses_the_card_at_once() {
    let world = world().await;
    world.joins_with_card(&world.ann, &world.dm, 9).await;
    let (_, bens, _) = world.joins_with_card(&world.ben, &world.dm, 10).await;
    let block = format!("/blocks/{}", world.ben.id);
    let (status, _) = world.asks(&world.ann, "POST", &block, None).await;
    assert!(status.is_success());
    support::wait::wait_until("the card to go", || {
        let channel = slimm_server::ids::ChannelId(world.dm.parse().unwrap());
        !world.state.voice.has_heartbeat(world.ben.id, channel)
    })
    .await;
    let (status, _) = kept(&world, &world.ben, &bens).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let id: Vec<u8> = (0..32)
        .map(|at| u8::from_str_radix(&bens[at * 2..at * 2 + 2], 16).unwrap())
        .collect();
    let channel = slimm_server::ids::ChannelId(world.dm.parse().unwrap());
    let registry = world.state.voice.encrypted_calls();
    let held = registry.keys(
        channel,
        world.ben.id,
        &id.try_into().unwrap(),
        std::time::Instant::now(),
    );
    assert!(held.is_err(), "the server still holds the card");
    let call = world
        .state
        .voice
        .running_call(slimm_server::ids::ChannelId(world.dm.parse().unwrap()));
    let call = call.map(|c| c.call_id.to_string()).unwrap_or_default();
    let (again, _) = card(&call, &world.dm, &world.ben.id.to_string(), 11);
    let (status, _) = world.brings(&world.ben, &world.dm, &again).await;
    assert_ne!(status, StatusCode::OK);
}

#[tokio::test]
async fn a_stranger_cannot_tell_a_running_call_from_none() {
    let world = world().await;
    let ask = async || {
        let guess = "09".repeat(32);
        let read = kept(&world, &world.admin, &guess).await;
        let sent = sends(&world, &world.admin, &guess, 1, &[(&guess, 1)]).await;
        [read, sent]
    };
    let before = ask().await;
    assert_eq!(before[0].0, StatusCode::FORBIDDEN);
    world.joins_with_card(&world.ann, &world.dm, 9).await;
    assert_eq!(ask().await, before);
}

#[tokio::test]
async fn an_app_the_server_forgot_is_told_to_wait_for_its_next_heartbeat() {
    let mut world = world().await;
    let (call, _, _) = world.joins_with_card(&world.ann, &world.dm, 9).await;
    let (mine, id) = card(&call, &world.dm, &world.ann.id.to_string(), 9);
    world.restarts().await;

    let (status, body) = world.brings(&world.ann, &world.dm, &mine).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(body["code"], "not_in_call");
    let beat = format!("/channels/{}/voice/heartbeat?card_id={id}", world.dm);
    let (_, body) = world.asks(&world.ann, "POST", &beat, None).await;
    assert_eq!(body["known"], false);
    let (status, body) = world.brings(&world.ann, &world.dm, &mine).await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

#[tokio::test]
async fn the_token_of_somebody_removed_gets_them_no_new_card() {
    let world = world().await;
    let (call, _, _) = world.joins_with_card(&world.ann, &world.dm, 9).await;
    world.joins_with_card(&world.ben, &world.dm, 10).await;
    let channel = slimm_server::ids::ChannelId(world.dm.parse().unwrap());
    let voice = &world.state.voice;
    voice
        .remove_participant(channel, world.ann.id)
        .await
        .unwrap();
    let (new, _) = card(&call, &world.dm, &world.ann.id.to_string(), 11);
    let (status, body) = world.brings(&world.ann, &world.dm, &new).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(body["code"], "not_in_call");

    world.token(&world.ann, &world.dm, NEW_APP).await;
    let (status, body) = world.brings(&world.ann, &world.dm, &new).await;
    assert_eq!(status, StatusCode::OK, "asking anew is allowed: {body}");
}

#[tokio::test]
async fn a_heartbeat_does_not_bring_back_somebody_who_was_removed() {
    let world = world().await;
    let (call, _, _) = world.joins_with_card(&world.ann, &world.dm, 9).await;
    world.joins_with_card(&world.ben, &world.dm, 10).await;
    let channel = slimm_server::ids::ChannelId(world.dm.parse().unwrap());
    let voice = &world.state.voice;
    voice
        .remove_participant(channel, world.ann.id)
        .await
        .unwrap();
    let beat = format!("/channels/{}/voice/heartbeat", world.dm);
    let (new, _) = card(&call, &world.dm, &world.ann.id.to_string(), 11);

    for is_in_the_room in [false, true] {
        if is_in_the_room {
            voice
                .live_state()
                .mark_joined(channel, world.ann.id, "PA_back", None);
        }
        let (status, body) = world.asks(&world.ann, "POST", &beat, None).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{is_in_the_room}");
        assert_eq!(body["code"], "not_in_call");
        assert!(!voice.has_heartbeat(world.ann.id, channel));
        let (status, _) = world.brings(&world.ann, &world.dm, &new).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{is_in_the_room}");
    }

    world.token(&world.ann, &world.dm, NEW_APP).await;
    let (status, _) = world.asks(&world.ann, "POST", &beat, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let (status, body) = world.brings(&world.ann, &world.dm, &new).await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

#[tokio::test]
async fn a_phone_that_fell_silent_comes_back_with_its_next_heartbeat() {
    let world = world().await;
    let (call, _, _) = world.joins_with_card(&world.ann, &world.dm, 9).await;
    let voice = &world.state.voice;
    let later = std::time::Instant::now() + std::time::Duration::from_secs(600);
    assert_eq!(voice.sweep_stale_calls_at(later).await.len(), 1);

    let beat = format!("/channels/{}/voice/heartbeat", world.dm);
    let (status, _) = world.asks(&world.ann, "POST", &beat, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let (mine, _) = card(&call, &world.dm, &world.ann.id.to_string(), 9);
    let (status, body) = world.brings(&world.ann, &world.dm, &mine).await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

#[tokio::test]
async fn a_late_goodbye_does_not_spoil_a_newer_token() {
    let world = world().await;
    let (call, first, _) = world.joins_with_card(&world.ann, &world.dm, 9).await;
    let (status, _) = world.token(&world.ann, &world.dm, NEW_APP).await;
    assert_eq!(status, StatusCode::OK);
    let beat = format!("/channels/{}/voice/heartbeat", world.dm);
    let bye = format!("{beat}?card_id={first}&left_ms=5000");
    let (status, _) = world.asks(&world.ann, "DELETE", &bye, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);

    let (status, body) = world.asks(&world.ann, "POST", &beat, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
    let (second, _) = card(&call, &world.dm, &world.ann.id.to_string(), 10);
    let (status, body) = world.brings(&world.ann, &world.dm, &second).await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

#[tokio::test]
async fn a_replaced_device_neither_comes_back_nor_takes_the_new_one_along() {
    let world = world().await;
    let (call, first, _) = world.joins_with_card(&world.ann, &world.dm, 9).await;
    let (_, second, _) = world.joins_with_card(&world.ann, &world.dm, 10).await;
    let (old, _) = card(&call, &world.dm, &world.ann.id.to_string(), 9);
    let (status, body) = world.brings(&world.ann, &world.dm, &old).await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(body["code"], "card_replaced");

    let bye = |id: &str| format!("/channels/{}/voice/heartbeat?card_id={id}", world.dm);
    let (status, _) = world.asks(&world.ann, "DELETE", &bye(&first), None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let channel = slimm_server::ids::ChannelId(world.dm.parse().unwrap());
    assert!(world.state.voice.has_heartbeat(world.ann.id, channel));
    assert_eq!(kept(&world, &world.ann, &second).await.0, StatusCode::OK);

    world.asks(&world.ann, "DELETE", &bye(&second), None).await;
    assert!(!world.state.voice.has_heartbeat(world.ann.id, channel));
}

/// Other people make an app send keys, which must not cost it its place in the call.
#[tokio::test]
async fn sending_many_keys_leaves_the_heartbeat_its_allowance() {
    let world = world().await;
    let (_, anns, _) = world.joins_with_card(&world.ann, &world.dm, 9).await;
    let (_, bens, _) = world.joins_with_card(&world.ben, &world.dm, 10).await;
    let mut refused = false;
    for number in 1..=200 {
        let (status, _) = sends(&world, &world.ann, &anns, number, &[(&bens, 1)]).await;
        refused |= status == StatusCode::TOO_MANY_REQUESTS;
    }
    assert!(refused, "keys have a limit of their own");
    let beat = format!("/channels/{}/voice/heartbeat", world.dm);
    let (status, _) = world.asks(&world.ann, "POST", &beat, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
}
