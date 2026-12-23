// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Removing an emptied temporary voice room, and keeping it while a join is in flight.

use std::pin::pin;

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::ids::{CanvasObjectId, ChannelId, UserId};
use slimm_server::store::PlaceRequest;
use tower::ServiceExt;

use super::voice_rooms::{signed_webhook, world};
use crate::support;
use crate::support::wait::held_back;

#[tokio::test]
async fn an_empty_room_is_removed_and_a_busy_one_or_a_plain_channel_is_not() {
    let w = world("slimm-rooms-cleanup").await;
    let room = w.open_room(&w.alice.0).await;
    let id = room["id"].as_str().unwrap().to_owned();

    w.present.lock().unwrap().push(w.bob.1.clone());
    w.remove_if_empty(&id).await;
    assert!(w.listed(&w.alice.0, &id).await, "someone is still in it");

    w.present.lock().unwrap().clear();
    w.remove_if_empty(&w.lobby).await;
    assert!(
        w.listed(&w.alice.0, &w.lobby).await,
        "a lobby is never removed"
    );
    w.remove_if_empty(&id).await;
    assert!(!w.listed(&w.alice.0, &id).await, "the empty room is gone");

    let again = w.open_room(&w.alice.0).await;
    assert_ne!(
        again["id"],
        json!(id),
        "a fresh room after the old one went"
    );
}

#[tokio::test]
async fn an_empty_room_goes_only_once_the_change_before_it_was_told() {
    let w = world("slimm-rooms-cleanup-turn").await;
    let room = w.open_room(&w.alice.0).await;
    let id = room["id"].as_str().unwrap().to_owned();

    let told = w.hub.channel_news().await;
    let mut removal = pin!(w.remove_if_empty(&id));
    held_back(removal.as_mut(), &w.pool).await;
    assert!(w.listed(&w.alice.0, &id).await, "removed out of turn");
    drop(told);
    removal.await;
    assert!(!w.listed(&w.alice.0, &id).await, "the empty room is gone");
}

#[tokio::test]
async fn a_removed_room_takes_its_board_with_it() {
    let w = world("slimm-rooms-cleanup-board").await;
    let room = w.open_room(&w.alice.0).await;
    let id = ChannelId(room["id"].as_str().unwrap().parse().unwrap());
    let request = PlaceRequest {
        kind: "stroke",
        bounds: (0.0, 0.0, 1.0, 1.0),
        props: "{}",
        attachment: None,
    };
    let actor = UserId(w.alice.1.parse().unwrap());
    w.store
        .place_canvas_object(id, actor, CanvasObjectId::generate(), request)
        .await
        .expect("placed");

    w.remove_if_empty(&id.to_string()).await;

    let left: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM canvas_objects WHERE channel_id = ?")
        .bind(id)
        .fetch_one(&w.pool)
        .await
        .unwrap();
    assert_eq!(left, 0);
}

#[tokio::test]
async fn an_empty_room_with_a_join_in_flight_is_kept_until_the_grace_passes() {
    let w = world("slimm-rooms-pending-join").await;
    let room = w.open_room(&w.alice.0).await;
    let id = room["id"].as_str().unwrap().to_owned();

    assert_eq!(w.token_status(&w.bob.0, &id).await, StatusCode::OK);
    w.remove_if_empty(&id).await;
    assert!(
        w.listed(&w.alice.0, &id).await,
        "a member who just got a token is still joining"
    );
}

#[tokio::test]
async fn the_last_person_leaving_removes_the_room_through_the_webhook() {
    let w = world("slimm-rooms-webhook").await;
    let room = w.open_room(&w.alice.0).await;
    let id = room["id"].as_str().unwrap().to_owned();
    let left = json!({
        "event": "participant_left",
        "room": { "name": format!("channel-{id}") },
        "participant": { "identity": w.alice.1 },
    });
    let status = w
        .app
        .clone()
        .oneshot(signed_webhook(&left))
        .await
        .unwrap()
        .status();
    assert_eq!(status, StatusCode::NO_CONTENT);
    support::wait::wait_until_async("the emptied room to leave the list", || async {
        !w.listed(&w.alice.0, &id).await
    })
    .await;
}

#[tokio::test]
async fn a_kick_from_a_temporary_room_is_logged_under_its_lobby_not_its_owner() {
    let w = world("slimm-rooms-kick-log").await;
    let room = w.open_room(&w.alice.0).await;
    let room = room["id"].as_str().unwrap().to_owned();
    let kick = format!("/channels/{room}/voice/participants/{}/kick", w.bob.1);
    let (status, body) = w.call("POST", &kick, &w.admin, Value::Null).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");

    let lobby = format!("/channels/{}", w.lobby);
    let (status, body) = w.call("DELETE", &lobby, &w.admin, Value::Null).await;
    assert!(status.is_success(), "{status} {body}");
    let (status, body) = w.call("POST", &kick, &w.admin, Value::Null).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");

    let (_, history) = w
        .call("GET", "/reports/history", &w.admin, Value::Null)
        .await;
    let reasons: Vec<&Value> = history
        .as_array()
        .unwrap()
        .iter()
        .filter(|entry| entry["action"] == "voice_kick")
        .map(|entry| &entry["reason"])
        .collect();
    assert_eq!(
        reasons,
        [&json!("Voice room"), &json!("join-to-create")],
        "newest first: {history}"
    );
}
