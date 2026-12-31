// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A client that shows another Space says so, and its person is told as online with `elsewhere`:
//! never while a socket of theirs is on screen here, never for anybody who is not plainly online,
//! and never faster than somebody can switch.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::time::{Duration, Instant};

use axum::http::StatusCode;
use futures_util::SinkExt;
use serde_json::{Value, json};
use slimm_server::http::{self, AppState};
use slimm_server::hub::Hub;
use slimm_server::ids::UserId;
use slimm_server::presence;
use slimm_server::store::Store;
use tokio_tungstenite::connect_async;
use tokio_tungstenite::tungstenite::Message as WsMessage;
use tower::ServiceExt;

use crate::support;
use support::app::request_authed as request;
use support::ws::{
    Client, assert_no_frame_of_type, connect, read_frame, serve, settle, user_ticket,
    wait_for_frame,
};

const SETTLE: Duration = Duration::from_millis(40);

struct World {
    state: AppState,
    store: Store,
    addr: SocketAddr,
    bob: Client,
    bob_token: String,
    _guard: support::TestDbGuard,
}

/// Bob, who only watches, on a server where a switch settles in [`SETTLE`].
async fn world(settle_for: Duration) -> World {
    let (store, guard) = support::new_store("slimm-presence-elsewhere").await;
    let state = support::app::builder(store.clone())
        .hub(Hub::with_screen_settle(settle_for))
        .build();
    let addr = serve(state.clone()).await;
    let (bob_token, ticket, _) = user_ticket(&store, "bob").await;
    let mut bob = connect(addr, &ticket).await;
    drain(&mut bob).await;
    World {
        state,
        store,
        addr,
        bob,
        bob_token,
        _guard: guard,
    }
}

async fn send(ws: &mut Client, frame: Value) {
    ws.send(WsMessage::Text(frame.to_string())).await.unwrap();
}

/// Opens a socket whose hello says `more` beside what every hello says.
async fn connect_saying(addr: SocketAddr, ticket: &str, more: Value) -> Client {
    let (mut ws, _) = connect_async(format!("ws://{addr}/ws")).await.unwrap();
    let mut hello = json!({ "type": "hello", "ticket": ticket, "protocol": 1 });
    hello
        .as_object_mut()
        .unwrap()
        .extend(more.as_object().unwrap().clone());
    send(&mut ws, hello).await;
    assert_eq!(read_frame(&mut ws).await["type"], "hello");
    ws
}

async fn another_ticket(store: &Store, user: UserId) -> String {
    let tokens = store.open_session(user, "other device").await.unwrap();
    let ctx = store.authenticate(&tokens.access_token).await.unwrap();
    store.mint_ws_ticket(&ctx.unwrap()).await.unwrap().0
}

/// Reads everything that is on its way until nothing comes any more.
async fn drain(ws: &mut Client) {
    while wait_for_frame(ws, "presence.changed", Duration::from_millis(200))
        .await
        .is_some()
    {}
}

async fn next_change(ws: &mut Client) -> Value {
    wait_for_frame(ws, "presence.changed", Duration::from_secs(5))
        .await
        .expect("a presence change")
}

async fn show_another_space(ws: &mut Client) {
    send(
        ws,
        json!({ "type": "viewing", "channel_ids": [], "elsewhere": true }),
    )
    .await;
}

async fn show_this_space(ws: &mut Client) {
    send(ws, json!({ "type": "viewing", "channel_ids": [] })).await;
}

async fn asked(world: &World, user: UserId) -> Value {
    let response = http::router(world.state.clone())
        .oneshot(request(
            "GET",
            &format!("/presence?ids={user}"),
            &world.bob_token,
            None,
        ))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX).await;
    let entries: Vec<Value> = serde_json::from_slice(&bytes.unwrap()).unwrap();
    entries[0].clone()
}

#[tokio::test]
async fn somebody_who_looks_at_another_space_is_online_and_elsewhere_until_back() {
    let mut world = world(SETTLE).await;
    let (_, ticket, alice) = user_ticket(&world.store, "alice").await;
    let mut ws = connect(world.addr, &ticket).await;
    let came = next_change(&mut world.bob).await;
    assert_eq!(came["status"], "online");
    assert!(came.get("elsewhere").is_none(), "{came}");

    show_another_space(&mut ws).await;
    let left = next_change(&mut world.bob).await;
    assert_eq!(left["status"], "online", "elsewhere is still online");
    assert_eq!(left["elsewhere"], true);
    assert_eq!(asked(&world, alice).await["elsewhere"], true);
    assert_eq!(asked(&world, alice).await["status"], "online");

    show_this_space(&mut ws).await;
    let back = next_change(&mut world.bob).await;
    assert!(back.get("elsewhere").is_none(), "{back}");
    assert!(asked(&world, alice).await.get("elsewhere").is_none());
}

#[tokio::test]
async fn a_socket_that_opens_out_of_sight_is_elsewhere_from_the_first_frame() {
    let mut world = world(SETTLE).await;
    let (_, ticket, _) = user_ticket(&world.store, "alice").await;
    let hello = json!({ "active": true, "elsewhere": true });
    let _ws = connect_saying(world.addr, &ticket, hello).await;
    assert_eq!(next_change(&mut world.bob).await["elsewhere"], true);
    assert_no_frame_of_type(&mut world.bob, "presence.changed").await;
}

#[tokio::test]
async fn one_socket_that_shows_this_space_or_does_not_say_counts_as_here() {
    let mut world = world(SETTLE).await;
    let (_, ticket, alice) = user_ticket(&world.store, "alice").await;
    let mut ws = connect(world.addr, &ticket).await;
    show_another_space(&mut ws).await;
    settle(&mut ws).await;
    drain(&mut world.bob).await;
    assert_eq!(asked(&world, alice).await["elsewhere"], true);

    let older = another_ticket(&world.store, alice).await;
    let older = connect(world.addr, &older).await;
    let here = next_change(&mut world.bob).await;
    assert!(here.get("elsewhere").is_none(), "{here}");

    drop(older);
    assert_eq!(next_change(&mut world.bob).await["elsewhere"], true);
}

#[tokio::test]
async fn switching_away_and_back_at_once_tells_nobody() {
    let mut world = world(Duration::from_millis(400)).await;
    let (_, ticket, alice) = user_ticket(&world.store, "alice").await;
    let mut ws = connect(world.addr, &ticket).await;
    drain(&mut world.bob).await;
    for _ in 0..5 {
        show_another_space(&mut ws).await;
        show_this_space(&mut ws).await;
    }
    show_another_space(&mut ws).await;
    settle(&mut ws).await;
    assert!(
        asked(&world, alice).await.get("elsewhere").is_none(),
        "whoever asks now is told what everybody else was told"
    );
    show_this_space(&mut ws).await;
    assert!(
        wait_for_frame(&mut world.bob, "presence.changed", Duration::from_secs(1))
            .await
            .is_none(),
        "nothing changed for anybody"
    );
}

#[tokio::test]
async fn only_somebody_plainly_online_is_elsewhere() {
    let mut world = world(SETTLE).await;
    let (token, ticket, alice) = user_ticket(&world.store, "alice").await;
    let mut ws = connect(world.addr, &ticket).await;
    show_another_space(&mut ws).await;
    settle(&mut ws).await;
    for (visibility, status) in [("away", "away"), ("dnd", "dnd"), ("hidden", "offline")] {
        let body = json!({ "visibility": visibility });
        let answer = http::router(world.state.clone())
            .oneshot(request("PATCH", "/presence", &token, Some(body)))
            .await
            .unwrap();
        assert_eq!(answer.status(), StatusCode::OK);
        let told = asked(&world, alice).await;
        assert_eq!(told["status"], status);
        assert!(told.get("elsewhere").is_none(), "{visibility}: {told}");
    }

    drain(&mut world.bob).await;
    show_this_space(&mut ws).await;
    show_another_space(&mut ws).await;
    assert_no_frame_of_type(&mut world.bob, "presence.changed").await;
}

/// The phone of somebody busy or away closes while their desktop shows another Space: that shows
/// nobody anything, so nobody hears a frame that would hint at it.
#[tokio::test]
async fn a_closing_socket_of_somebody_not_plainly_online_tells_nothing() {
    let mut world = world(SETTLE).await;
    let (token, ticket, alice) = user_ticket(&world.store, "alice").await;
    let mut desktop = connect(world.addr, &ticket).await;
    let other = another_ticket(&world.store, alice).await;
    let mut phone = connect(world.addr, &other).await;
    show_another_space(&mut desktop).await;
    settle(&mut desktop).await;
    settle(&mut phone).await;
    let body = json!({ "visibility": "dnd" });
    let answer = http::router(world.state.clone())
        .oneshot(request("PATCH", "/presence", &token, Some(body)))
        .await
        .unwrap();
    assert_eq!(answer.status(), StatusCode::OK);
    drain(&mut world.bob).await;

    phone.close(None).await.unwrap();
    assert_no_frame_of_type(&mut world.bob, "presence.changed").await;
}

/// Coming back by opening another Space is two things at once, and only the second has to settle.
#[tokio::test]
async fn coming_back_is_told_at_once_also_while_a_switch_settles() {
    let mut world = world(Duration::from_secs(4)).await;
    let (_, ticket, _) = user_ticket(&world.store, "alice").await;
    let mut ws = connect_saying(world.addr, &ticket, json!({ "active": false })).await;
    assert_eq!(next_change(&mut world.bob).await["status"], "away");
    drain(&mut world.bob).await;

    show_another_space(&mut ws).await;
    settle(&mut ws).await;
    send(&mut ws, json!({ "type": "active" })).await;
    let back = wait_for_frame(&mut world.bob, "presence.changed", Duration::from_secs(2)).await;
    let back = back.expect("told before the switch has settled");
    assert_eq!(back["status"], "online");
    assert!(back.get("elsewhere").is_none(), "{back}");
    assert_eq!(next_change(&mut world.bob).await["elsewhere"], true);
}

#[tokio::test]
async fn somebody_who_is_away_is_not_elsewhere() {
    let mut world = world(SETTLE).await;
    let (_, ticket, alice) = user_ticket(&world.store, "alice").await;
    let hello = json!({ "active": false, "elsewhere": true });
    let _ws = connect_saying(world.addr, &ticket, hello).await;
    let told = next_change(&mut world.bob).await;
    assert_eq!(told["status"], "away");
    assert!(told.get("elsewhere").is_none(), "{told}");
    assert!(asked(&world, alice).await.get("elsewhere").is_none());
}

/// The poll that notices somebody going idle runs every half minute; nobody has to wait for it
/// to see them come back.
#[tokio::test]
async fn somebody_who_comes_back_is_online_at_once() {
    let mut world = world(SETTLE).await;
    let (_, ticket, _) = user_ticket(&world.store, "alice").await;
    let mut ws = connect_saying(world.addr, &ticket, json!({ "active": false })).await;
    assert_eq!(next_change(&mut world.bob).await["status"], "away");
    drain(&mut world.bob).await;

    send(&mut ws, json!({ "type": "active" })).await;
    assert_eq!(next_change(&mut world.bob).await["status"], "online");
    send(&mut ws, json!({ "type": "active" })).await;
    assert_no_frame_of_type(&mut world.bob, "presence.changed").await;
}

#[tokio::test]
async fn a_second_device_in_use_ends_away_at_once() {
    let mut world = world(SETTLE).await;
    let (_, ticket, alice) = user_ticket(&world.store, "alice").await;
    let _ws = connect_saying(world.addr, &ticket, json!({ "active": false })).await;
    drain(&mut world.bob).await;
    let long_ago = Instant::now() - presence::IDLE_TIMEOUT - Duration::from_secs(1);
    world.state.hub.presence().touch_at(alice, long_ago);

    let other = another_ticket(&world.store, alice).await;
    let _phone = connect_saying(world.addr, &other, json!({ "active": true })).await;
    assert_eq!(next_change(&mut world.bob).await["status"], "online");
}

/// How many people switch, and how many of them watch.
const CROWD: usize = 200;
const VIEWERS: usize = 3;

/// Everybody switches Spaces three times in a row at the same moment, as when a raid is called:
/// each viewer hears once about each person, whatever they did in between.
#[tokio::test]
async fn a_crowd_that_switches_costs_each_viewer_one_frame_a_person() {
    let mut world = world(Duration::from_millis(1500)).await;
    let mut crowd = Vec::new();
    for number in 0..CROWD {
        let (_, ticket, id) = user_ticket(&world.store, &format!("member{number}")).await;
        crowd.push((id.to_string(), connect(world.addr, &ticket).await));
    }
    let mut viewers = Vec::new();
    for number in 0..VIEWERS {
        let (_, ticket, _) = user_ticket(&world.store, &format!("viewer{number}")).await;
        viewers.push(connect(world.addr, &ticket).await);
    }
    for viewer in std::iter::once(&mut world.bob).chain(&mut viewers) {
        drain(viewer).await;
    }

    for _ in 0..3 {
        for (_, ws) in &mut crowd {
            show_another_space(ws).await;
            show_this_space(ws).await;
        }
    }
    for (_, ws) in &mut crowd {
        show_another_space(ws).await;
    }

    for viewer in &mut viewers {
        let mut heard: HashMap<String, usize> = HashMap::new();
        while heard.len() < CROWD {
            let frame = next_change(viewer).await;
            assert_eq!(frame["elsewhere"], true, "only where each of them ended");
            let about = frame["user_id"].as_str().unwrap().to_owned();
            *heard.entry(about).or_default() += 1;
        }
        assert_no_frame_of_type(viewer, "presence.changed").await;
        assert!(crowd.iter().all(|(id, _)| heard[id] == 1), "each only once");
    }
}
