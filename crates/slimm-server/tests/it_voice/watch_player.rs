// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The player a bot states for its watch session, and the revision viewers
//! re-read it by. See docs/decisions/0050-watch-party-sync-authority-and-direct-play.md.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::hub::Event;
use slimm_server::ratelimit::RateLimiter;

use crate::support::watch_world::{World, call, film, session_uri, world};

async fn register_controls(w: &World) {
    let controls = json!({ "call_controls": [
        { "id": "jf-captions", "label": "Captions", "icon": "captions" },
        { "id": "jf-back", "label": "Back", "icon": "skip_previous" }
    ]});
    let (status, _) = call(w, "PUT", "/bots/ui", &w.bot, Some(controls)).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
}

fn player() -> Value {
    json!({
        "seek_control_id": "jf-seek",
        "hidden_control_ids": ["jf-back"],
        "choices": [{
            "control_id": "jf-captions",
            "selected_id": "s2",
            "options": [{ "id": "off", "label": "Off" }, { "id": "s2", "label": " English " }]
        }]
    })
}

fn with_player(player: Value) -> Value {
    let mut body = film(1_000, true);
    body["player"] = player;
    body
}

async fn put(w: &World, body: Value) -> StatusCode {
    call(w, "PUT", &session_uri(w.voice), &w.bot, Some(body))
        .await
        .0
}

async fn read(w: &World) -> Value {
    call(w, "GET", &session_uri(w.voice), &w.member, None)
        .await
        .1
}

fn unclocked(mut session: Value) -> Value {
    session.as_object_mut().unwrap().remove("server_time_ms");
    session
}

#[tokio::test]
async fn a_player_is_stored_trimmed_and_read_back_and_absent_otherwise() {
    let w = world().await;
    register_controls(&w).await;
    assert_eq!(put(&w, film(0, true)).await, StatusCode::NO_CONTENT);
    assert!(read(&w).await["player"].is_null());

    assert_eq!(put(&w, with_player(player())).await, StatusCode::NO_CONTENT);
    let body = read(&w).await;
    assert_eq!(body["player"]["seek_control_id"], "jf-seek");
    assert_eq!(body["player"]["hidden_control_ids"], json!(["jf-back"]));
    assert_eq!(body["player"]["choices"][0]["selected_id"], "s2");
    assert_eq!(
        body["player"]["choices"][0]["options"][1]["label"],
        "English"
    );
}

#[tokio::test]
async fn the_revision_moves_for_a_change_and_not_for_a_restated_position() {
    let w = world().await;
    register_controls(&w).await;
    put(&w, with_player(player())).await;
    let first = read(&w).await["revision"].as_i64().unwrap();

    let mut moved = with_player(player());
    moved["position_ms"] = json!(90_000);
    moved["playing"] = json!(false);
    put(&w, moved).await;
    assert_eq!(read(&w).await["revision"].as_i64().unwrap(), first);

    let mut other = player();
    other["choices"][0]["selected_id"] = json!("off");
    put(&w, with_player(other)).await;
    let second = read(&w).await["revision"].as_i64().unwrap();
    assert!(second > first, "a new selection is a change");

    let mut retitled = with_player(player());
    retitled["title"] = json!("Another Cut");
    put(&w, retitled).await;
    assert!(read(&w).await["revision"].as_i64().unwrap() > second);
}

#[tokio::test]
async fn a_tick_carries_the_revision() {
    let w = world().await;
    register_controls(&w).await;
    let mut ephemeral = w.state.hub.subscribe_ephemeral();
    put(&w, with_player(player())).await;
    let revision = read(&w).await["revision"].as_i64().unwrap();
    match ephemeral.try_recv().unwrap() {
        Event::WatchTick { revision: seen, .. } => assert_eq!(seen, revision),
        other => panic!("expected a watch tick, got {other:?}"),
    }
}

#[tokio::test]
async fn a_bad_player_is_refused_and_changes_nothing() {
    let mut w = world().await;
    register_controls(&w).await;
    put(&w, with_player(player())).await;
    let before = unclocked(read(&w).await);

    let many = |n: usize| (0..n).map(|i| format!("c{i}")).collect::<Vec<_>>();
    let option = |id: &str, label: &str| json!({ "id": id, "label": label });
    let bad = [
        json!({ "seek_control_id": "no spaces" }),
        json!({ "hidden_control_ids": many(9) }),
        json!({ "choices": [{ "control_id": "ghost", "options": [option("a", "A")] }] }),
        json!({ "choices": [{ "control_id": "jf-captions", "options": [] }] }),
        json!({ "choices": [{ "control_id": "jf-captions", "selected_id": "z", "options": [option("a", "A")] }] }),
        json!({ "choices": [{ "control_id": "jf-captions", "options": [option("a", "A"), option("a", "B")] }] }),
        json!({ "choices": [{ "control_id": "jf-captions", "options": [option("a", "Hid\u{202E}den")] }] }),
        json!({ "choices": [{ "control_id": "jf-captions", "options": [option("a", &"x".repeat(65))] }] }),
        json!({ "choices": [
            { "control_id": "jf-captions", "options": [option("a", "A")] },
            { "control_id": "jf-captions", "options": [option("b", "B")] }
        ] }),
    ];
    for player in bad {
        w.state.limiter = RateLimiter::new();
        assert_eq!(
            put(&w, with_player(player.clone())).await,
            StatusCode::BAD_REQUEST,
            "{player}"
        );
    }
    let ids = many(MAX_PLUS_ONE);
    let too_many: Vec<Value> = ids
        .iter()
        .map(|id| json!({ "control_id": id, "options": [option("a", "A")] }))
        .collect();
    w.state.limiter = RateLimiter::new();
    let status = put(&w, with_player(json!({ "choices": too_many }))).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(unclocked(read(&w).await), before);
}

const MAX_PLUS_ONE: usize = 9;

#[tokio::test]
async fn a_player_of_sixty_four_long_options_fits_the_larger_body_limit() {
    let w = world().await;
    register_controls(&w).await;
    let options: Vec<Value> = (0..64)
        .map(|i| json!({ "id": format!("t{i}"), "label": "x".repeat(64) }))
        .collect();
    let big = json!({ "choices": [{ "control_id": "jf-captions", "options": options }] });
    assert_eq!(put(&w, with_player(big)).await, StatusCode::NO_CONTENT);
    assert_eq!(
        read(&w).await["player"]["choices"][0]["options"][63]["id"],
        "t63"
    );
}
