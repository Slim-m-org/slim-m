// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Joining, ringing, playing, drawing and launching name why they are refused, as sending does,
//! and a channel the caller cannot see answers them like one that is not there.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::ids::{ChannelId, RoleId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::Store;
use slimm_server::voice::VoiceService;
use uuid::Uuid;

use crate::support;
use support::app::{call_as, register_id_token};
use support::call_audio_world::now_ms;

struct World {
    store: Store,
    app: axum::Router,
    everyone: RoleId,
    owner: UserId,
    bob: (UserId, String),
    _guard: support::TestDbGuard,
}

async fn world() -> World {
    let (store, guard) = support::new_store("slimm-refusals-say-why").await;
    let (owner, _) = register_id_token(&store, "owner").await;
    store.bootstrap_deployment(owner).await.unwrap();
    let everyone = store.list_roles().await.unwrap();
    let everyone = everyone.iter().find(|r| r.is_everyone).unwrap().id;
    let bob = register_id_token(&store, "bob").await;
    let voice = VoiceService::for_test(
        "http://127.0.0.1:1",
        "key",
        "a-secret-at-least-32-chars-long!",
    );
    World {
        app: support::app::builder(store.clone()).voice(voice).router(),
        store,
        everyone,
        owner,
        bob,
        _guard: guard,
    }
}

fn id() -> String {
    Uuid::now_v7().to_string()
}

/// Every request of bob's that a timeout refuses in a call or on a board in `channel`.
fn asked_in(channel: ChannelId, owner: UserId) -> Vec<(String, Option<Value>)> {
    let place = json!({
        "id": id(), "kind": "rect", "x": 0.0, "y": 0.0, "w": 10.0, "h": 10.0, "props": {},
    });
    let shift = || json!({ "id": id(), "kind": "move", "object_id": id(), "x": 1.0, "y": 1.0, "w": 9.0, "h": 9.0 });
    let stamp = json!({
        "id": id(), "target_user_id": owner.to_string(), "emoji": "\u{1F44D}", "x": 0.5, "y": 0.5, "size": 0.1,
    });
    let at = |rest: &str| format!("/channels/{channel}/{rest}");
    vec![
        (at("voice/token"), None),
        (at("voice/room"), None),
        (at("voice/transcript"), None),
        (at(&format!("voice/soundboard/{}/play", id())), None),
        (at("voice/screen-stamps"), Some(stamp)),
        (
            at("messages/apps"),
            Some(json!({ "id": id(), "module_id": "com.example.game", "command": "play" })),
        ),
        (at("canvas/objects"), Some(place)),
        (at("canvas/ops"), Some(shift())),
        (at("canvas/ops/batch"), Some(json!({ "ops": [shift()] }))),
    ]
}

async fn refusal_of(w: &World, uri: &str, body: Option<Value>) -> Value {
    let (status, answer) = call_as(&w.app, "POST", uri, &w.bob.1, body).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{uri}: {answer}");
    answer
}

async fn time_bob_out(w: &World) -> i64 {
    let until = now_ms() + 60_000;
    w.store
        .set_member_timeout(w.bob.0, until, Some("cool off"), w.owner)
        .await
        .unwrap();
    until
}

fn assert_timed_out(answer: &Value, until: i64, uri: &str) {
    assert_eq!(answer["code"], "timed_out", "{uri}: {answer}");
    assert_eq!(answer["timed_out_until"], until, "{uri}");
    assert_eq!(answer["timeout_reason"], "cool off", "{uri}");
}

#[tokio::test]
async fn a_timed_out_member_is_told_so_wherever_it_holds_them_back() {
    let w = world().await;
    let board = w.store.create_channel("board", "canvas").await.unwrap().id;
    let until = time_bob_out(&w).await;
    for (uri, body) in asked_in(board, w.owner) {
        assert_timed_out(&refusal_of(&w, &uri, body).await, until, &uri);
    }

    let dm = w.store.open_dm(w.bob.0, w.owner).await.unwrap().id;
    let uri = format!("/channels/{dm}/voice/ring");
    assert_timed_out(&refusal_of(&w, &uri, None).await, until, &uri);
}

/// The timeout is bob's own to know, but naming it would tell a hidden channel from none.
async fn assert_nothing_is_said_in(w: &World, channel: ChannelId) {
    time_bob_out(w).await;
    for (uri, body) in asked_in(channel, w.owner) {
        let answer = refusal_of(w, &uri, body).await;
        assert_eq!(
            answer,
            json!({ "error": "insufficient permissions" }),
            "{uri}"
        );
    }
}

#[tokio::test]
async fn a_hidden_channel_says_nothing_of_the_reason() {
    let w = world().await;
    let hidden = w.store.create_channel("hidden", "canvas").await.unwrap().id;
    let (none, view) = (Permissions::NONE, Permissions::VIEW_CHANNEL);
    w.store
        .set_role_overwrite(hidden, w.everyone, none, view)
        .await
        .unwrap();
    assert_nothing_is_said_in(&w, hidden).await;
}

#[tokio::test]
async fn a_missing_channel_answers_the_same() {
    let w = world().await;
    assert_nothing_is_said_in(&w, ChannelId(Uuid::now_v7())).await;
}

#[tokio::test]
async fn calling_across_a_block_says_so() {
    let w = world().await;
    let dm = w.store.open_dm(w.bob.0, w.owner).await.unwrap().id;
    w.store.block_user(w.bob.0, w.owner).await.unwrap();
    for route in ["token", "ring"] {
        let uri = format!("/channels/{dm}/voice/{route}");
        assert_eq!(refusal_of(&w, &uri, None).await["code"], "blocked", "{uri}");
    }
}
