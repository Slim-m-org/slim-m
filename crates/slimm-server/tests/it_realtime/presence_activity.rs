// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Rich-presence activity: it fans out with presence, is refused when
//! malformed or over the cap, is rate limited, and never reaches anyone
//! presence would not (appear-offline, or no live socket).

use std::time::Duration;

use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use slimm_server::http::{self, AppState};
use slimm_server::hub::Hub;
use tower::ServiceExt;

use crate::support;
use support::ws::{Client, connect, read_frame, serve, user_ticket};

use support::app::request_authed as request;

/// Reads frames until one is a `presence.changed` for `user_id`, ignoring any
/// other event kind. Bounded so a missing event fails the test instead of
/// hanging it.
async fn next_presence_for(ws: &mut Client, user_id: &str) -> Value {
    let outcome = tokio::time::timeout(Duration::from_secs(2), async {
        loop {
            let frame = read_frame(ws).await;
            if frame["type"] == "presence.changed" && frame["user_id"] == user_id {
                return frame;
            }
        }
    })
    .await;
    outcome.unwrap_or_else(|_| panic!("no presence.changed for {user_id} arrived in time"))
}

async fn send(state: &AppState, req: Request<Body>) -> StatusCode {
    http::router(state.clone())
        .oneshot(req)
        .await
        .unwrap()
        .status()
}

async fn put_activity(state: &AppState, token: &str, body: Value) -> StatusCode {
    send(
        state,
        request("PUT", "/presence/activity", token, Some(body)),
    )
    .await
}

async fn lookup(state: &AppState, token: &str, target: &str) -> Value {
    let response = http::router(state.clone())
        .oneshot(request(
            "GET",
            &format!("/presence?ids={target}"),
            token,
            None,
        ))
        .await
        .unwrap();
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .unwrap();
    serde_json::from_slice::<Vec<Value>>(&bytes)
        .unwrap()
        .remove(0)
}

/// True when no `presence.changed` for `user_id` arrives within a short window.
async fn no_presence_for(ws: &mut Client, user_id: &str) -> bool {
    tokio::time::timeout(Duration::from_millis(400), next_presence_for(ws, user_id))
        .await
        .is_err()
}

fn track(title: &str) -> Value {
    json!({ "type": "listening", "title": title, "subtitle": "Artist" })
}

/// Waits for the next presence.changed for `user_id` that satisfies `pred`.
async fn presence_where(ws: &mut Client, user_id: &str, pred: impl Fn(&Value) -> bool) -> Value {
    let outcome = tokio::time::timeout(Duration::from_secs(2), async {
        loop {
            let frame = next_presence_for(ws, user_id).await;
            if pred(&frame) {
                return frame;
            }
        }
    })
    .await;
    outcome.unwrap_or_else(|_| panic!("no matching presence.changed for {user_id}"))
}

#[tokio::test]
async fn activity_fans_out_and_clears_on_delete_and_on_disconnect() {
    let (store, _guard) = support::new_store("slimm-presence-test").await;
    let state = support::app::builder(store.clone()).hub(Hub::new()).build();
    let (alice_access, alice_ticket, alice_id) = user_ticket(&store, "alice").await;
    let (bob_access, bob_ticket, _bob_id) = user_ticket(&store, "bob").await;
    let alice = alice_id.to_string();
    let addr = serve(state.clone()).await;

    let mut bob_ws = connect(addr, &bob_ticket).await;
    let alice_ws = connect(addr, &alice_ticket).await;
    presence_where(&mut bob_ws, &alice, |f| f["status"] == "online").await;

    assert_eq!(
        put_activity(&state, &alice_access, track("Song")).await,
        StatusCode::NO_CONTENT
    );
    let frame = presence_where(&mut bob_ws, &alice, |f| f.get("activity").is_some()).await;
    assert_eq!(frame["activity"]["type"], "listening");
    assert_eq!(frame["activity"]["title"], "Song");
    assert_eq!(frame["activities"][0]["title"], "Song");
    let listed = lookup(&state, &bob_access, &alice).await;
    assert_eq!(listed["activity"]["subtitle"], "Artist");

    let cleared = send(
        &state,
        request("DELETE", "/presence/activity", &alice_access, None),
    )
    .await;
    assert_eq!(cleared, StatusCode::NO_CONTENT);
    presence_where(&mut bob_ws, &alice, |f| f.get("activity").is_none()).await;

    put_activity(&state, &alice_access, track("Again")).await;
    presence_where(&mut bob_ws, &alice, |f| f.get("activity").is_some()).await;
    drop(alice_ws);
    let gone = presence_where(&mut bob_ws, &alice, |f| f["status"] == "offline").await;
    assert!(gone.get("activity").is_none());
    let after = lookup(&state, &bob_access, &alice).await;
    assert!(after.get("activity").is_none());
}

#[tokio::test]
async fn hidden_user_activity_is_invisible_to_others_but_not_to_self() {
    let (store, _guard) = support::new_store("slimm-presence-test").await;
    let state = support::app::builder(store.clone()).hub(Hub::new()).build();
    let (alice_access, alice_ticket, alice_id) = user_ticket(&store, "alice").await;
    let (bob_access, bob_ticket, _bob_id) = user_ticket(&store, "bob").await;
    let alice = alice_id.to_string();
    let addr = serve(state.clone()).await;
    let mut bob_ws = connect(addr, &bob_ticket).await;
    let _alice_ws = connect(addr, &alice_ticket).await;
    presence_where(&mut bob_ws, &alice, |f| f["status"] == "online").await;

    let hidden = send(
        &state,
        request(
            "PATCH",
            "/presence",
            &alice_access,
            Some(json!({ "visibility": "hidden" })),
        ),
    )
    .await;
    assert_eq!(hidden, StatusCode::OK);
    presence_where(&mut bob_ws, &alice, |f| f["status"] == "offline").await;

    put_activity(&state, &alice_access, track("Secret")).await;
    assert!(
        no_presence_for(&mut bob_ws, &alice).await,
        "a hidden member's activity change must send no frame"
    );
    assert!(
        lookup(&state, &bob_access, &alice)
            .await
            .get("activity")
            .is_none(),
        "hidden activity leaked over rest"
    );
    let own = lookup(&state, &alice_access, &alice).await;
    assert_eq!(own["activity"]["title"], "Secret");
}

#[tokio::test]
async fn a_hidden_members_activity_reaches_their_other_device_and_no_one_else() {
    let (store, _guard) = support::new_store("slimm-presence-hidden-own-device").await;
    let state = support::app::builder(store.clone()).hub(Hub::new()).build();
    let (alice_access, alice_ticket, alice_id) = user_ticket(&store, "alice").await;
    let (_bob_access, bob_ticket, _bob_id) = user_ticket(&store, "bob").await;
    let alice = alice_id.to_string();
    let addr = serve(state.clone()).await;
    let mut bob_ws = connect(addr, &bob_ticket).await;
    let _alice_phone = connect(addr, &alice_ticket).await;
    let ctx = store.authenticate(&alice_access).await.unwrap().unwrap();
    let (laptop_ticket, _) = store.mint_ws_ticket(&ctx).await.unwrap();
    let mut alice_laptop = connect(addr, &laptop_ticket).await;
    let hidden = send(
        &state,
        request(
            "PATCH",
            "/presence",
            &alice_access,
            Some(json!({ "visibility": "hidden" })),
        ),
    )
    .await;
    assert_eq!(hidden, StatusCode::OK);
    presence_where(&mut bob_ws, &alice, |f| f["status"] == "offline").await;

    put_activity(&state, &alice_access, track("Secret")).await;

    let own = presence_where(&mut alice_laptop, &alice, |f| f.get("activity").is_some()).await;
    assert_eq!(own["activity"]["title"], "Secret");
    assert!(no_presence_for(&mut bob_ws, &alice).await);
}

#[tokio::test]
async fn malformed_and_over_long_activity_is_refused() {
    let (store, _guard) = support::new_store("slimm-presence-test").await;
    let state = support::app::builder(store.clone()).hub(Hub::new()).build();
    let (access, _ticket, _id) = user_ticket(&store, "alice").await;
    let too_long = "x".repeat(slimm_server::presence_activity::MAX_TEXT_CHARS + 1);
    for body in [
        track(&too_long),
        json!({ "type": "listening", "title": "  " }),
        json!({ "type": "dancing", "title": "x" }),
        json!({ "type": "playing", "title": "x", "art_url": "http://evil.example/a.png" }),
    ] {
        assert_eq!(
            put_activity(&state, &access, body).await,
            StatusCode::BAD_REQUEST
        );
    }
}

const ART: &str = "https://i.scdn.co/image/ab67616d0000b273bc2dd68b840b1d4b7c9e5ad9";

#[tokio::test]
async fn art_and_source_round_trip_for_a_viewer() {
    let (store, _guard) = support::new_store("slimm-presence-test").await;
    let state = support::app::builder(store.clone()).hub(Hub::new()).build();
    let (alice_access, alice_ticket, alice_id) = user_ticket(&store, "alice").await;
    let (bob_access, _bob_ticket, _bob_id) = user_ticket(&store, "bob").await;
    let alice = alice_id.to_string();
    let _alice_ws = connect(serve(state.clone()).await, &alice_ticket).await;

    let body = json!({
        "type": "listening", "title": "Song", "subtitle": "Artist",
        "source": "Spotify", "art_url": ART,
    });
    assert_eq!(
        put_activity(&state, &alice_access, body).await,
        StatusCode::NO_CONTENT
    );
    let seen = lookup(&state, &bob_access, &alice).await;
    assert_eq!(seen["activity"]["source"], "Spotify");
    assert_eq!(seen["activity"]["art_url"], ART);
}

#[tokio::test]
async fn progress_round_trips_and_a_partial_or_out_of_range_set_is_refused() {
    let (store, _guard) = support::new_store("slimm-presence-progress").await;
    let state = support::app::builder(store.clone()).hub(Hub::new()).build();
    let (alice_access, alice_ticket, alice_id) = user_ticket(&store, "alice").await;
    let (bob_access, _bob_ticket, _bob_id) = user_ticket(&store, "bob").await;
    let alice = alice_id.to_string();
    let _alice_ws = connect(serve(state.clone()).await, &alice_ticket).await;

    let with = |extra: Value| {
        let mut body = track("Song");
        body.as_object_mut()
            .unwrap()
            .extend(extra.as_object().unwrap().clone());
        body
    };
    for bad in [
        json!({ "duration_ms": 200000 }),
        json!({ "duration_ms": 200000, "position_ms": 200001, "position_at": 1 }),
        json!({ "duration_ms": 0, "position_ms": 0, "position_at": 1 }),
    ] {
        assert_eq!(
            put_activity(&state, &alice_access, with(bad)).await,
            StatusCode::BAD_REQUEST
        );
    }
    let ok =
        json!({ "duration_ms": 200000, "position_ms": 5000, "position_at": 1700000000000_i64 });
    assert_eq!(
        put_activity(&state, &alice_access, with(ok)).await,
        StatusCode::NO_CONTENT
    );
    let seen = lookup(&state, &bob_access, &alice).await;
    assert_eq!(seen["activity"]["duration_ms"], 200000);
    assert_eq!(seen["activity"]["position_ms"], 5000);
    assert_eq!(seen["activity"]["position_at"], 1700000000000_i64);
}

#[tokio::test]
async fn art_url_outside_the_allowlist_is_refused() {
    let (store, _guard) = support::new_store("slimm-presence-test").await;
    let state = support::app::builder(store.clone()).hub(Hub::new()).build();
    let (access, _ticket, _id) = user_ticket(&store, "alice").await;
    let long_source = "s".repeat(slimm_server::presence_activity::MAX_SOURCE_CHARS + 1);
    for extra in [
        json!({ "art_url": "http://i.scdn.co/image/ab67616d0000b273bc2dd68b840b1d4b7c9e5ad9" }),
        json!({ "art_url": "https://evil.example/image/ab67616d0000b273bc2dd68b840b1d4b7c9e5ad9" }),
        json!({ "art_url": "" }),
        json!({ "source": long_source }),
        json!({ "source": "Fire\nfox" }),
    ] {
        let mut body = json!({ "type": "listening", "title": "x" });
        body.as_object_mut()
            .unwrap()
            .extend(extra.as_object().unwrap().clone());
        assert_eq!(
            put_activity(&state, &access, body.clone()).await,
            StatusCode::BAD_REQUEST,
            "{body}"
        );
    }
}

#[tokio::test]
async fn activity_writes_are_rate_limited() {
    let (store, _guard) = support::new_store("slimm-presence-test").await;
    let state = support::app::builder(store.clone()).hub(Hub::new()).build();
    let (access, _ticket, _id) = user_ticket(&store, "alice").await;
    for n in 0..6 {
        let status = put_activity(&state, &access, track(&format!("t{n}"))).await;
        assert_eq!(status, StatusCode::NO_CONTENT);
    }
    assert_eq!(
        put_activity(&state, &access, track("one too many")).await,
        StatusCode::TOO_MANY_REQUESTS
    );
}

#[tokio::test]
async fn a_hidden_members_connect_and_disconnect_send_no_frame() {
    let (store, _guard) = support::new_store("slimm-presence-test").await;
    let state = support::app::builder(store.clone()).hub(Hub::new()).build();
    let (_alice_access, alice_ticket, alice_id) = user_ticket(&store, "alice").await;
    let (_bob_access, bob_ticket, bob_id) = user_ticket(&store, "bob").await;
    let alice = alice_id.to_string();
    store
        .set_presence_visibility(alice_id, slimm_server::presence::Visibility::Hidden)
        .await
        .unwrap();
    let addr = serve(state.clone()).await;
    let mut bob_ws = connect(addr, &bob_ticket).await;
    let _ = next_presence_for(&mut bob_ws, &bob_id.to_string()).await;

    let alice_ws = connect(addr, &alice_ticket).await;
    assert!(
        no_presence_for(&mut bob_ws, &alice).await,
        "a hidden member connecting must send no frame"
    );
    drop(alice_ws);
    assert!(
        no_presence_for(&mut bob_ws, &alice).await,
        "a hidden member disconnecting must send no frame"
    );
}

#[tokio::test]
async fn an_unknown_activity_field_from_a_newer_client_is_ignored() {
    let (store, _guard) = support::new_store("slimm-presence-test").await;
    let state = support::app::builder(store.clone()).hub(Hub::new()).build();
    let (access, _ticket, _id) = user_ticket(&store, "alice").await;
    let mut body = track("Song");
    body["lyrics_line"] = json!("la la");
    assert_eq!(
        put_activity(&state, &access, body).await,
        StatusCode::NO_CONTENT
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn racing_visibility_toggles_leave_the_cache_equal_to_the_store() {
    let (store, _guard) = support::new_store("slimm-presence-test").await;
    let state = support::app::builder(store.clone()).hub(Hub::new()).build();
    let (access, ticket, id) = user_ticket(&store, "alice").await;
    let _ws = connect(serve(state.clone()).await, &ticket).await;
    for _ in 0..6 {
        let toggles = ["hidden", "online", "dnd", "away"].map(|v| {
            let (state, access) = (state.clone(), access.clone());
            tokio::spawn(async move {
                let body = json!({ "visibility": v });
                send(&state, request("PATCH", "/presence", &access, Some(body))).await
            })
        });
        let mut statuses = Vec::new();
        for toggle in toggles {
            statuses.push(toggle.await.unwrap());
        }
        assert!(statuses.contains(&StatusCode::OK), "{statuses:?}");
        let stored = store.presence_visibility(id).await.unwrap();
        assert_eq!(stored, state.hub.presence().visibility(id));
    }
}
#[tokio::test]
async fn only_the_account_itself_is_told_its_visibility() {
    let (store, _guard) = support::new_store("slimm-presence-test").await;
    let state = support::app::builder(store.clone()).hub(Hub::new()).build();
    let (alice_access, alice_ticket, alice_id) = user_ticket(&store, "alice").await;
    let (_bob_access, bob_ticket, _bob_id) = user_ticket(&store, "bob").await;
    let alice = alice_id.to_string();
    let addr = serve(state.clone()).await;
    let mut bob_ws = connect(addr, &bob_ticket).await;
    let mut alice_ws = connect(addr, &alice_ticket).await;
    presence_where(&mut bob_ws, &alice, |f| f["status"] == "online").await;

    let hidden = send(
        &state,
        request(
            "PATCH",
            "/presence",
            &alice_access,
            Some(json!({ "visibility": "hidden" })),
        ),
    )
    .await;
    assert_eq!(hidden, StatusCode::OK);

    let own = presence_where(&mut alice_ws, &alice, |f| f["visibility"] == "hidden").await;
    assert_eq!(own["status"], "online");
    let seen = presence_where(&mut bob_ws, &alice, |f| f["status"] == "offline").await;
    assert!(
        seen.get("visibility").is_none(),
        "visibility leaked: {seen}"
    );
}
