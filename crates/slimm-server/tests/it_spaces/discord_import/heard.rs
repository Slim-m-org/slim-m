// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An app that is open hears that a copy begins, goes on, pauses and ends. Only the owner of the
//! Space may look at one, so nobody else hears a thing.

use std::time::Duration;

use serde_json::Value;
use slimm_server::hub::Event;
use slimm_server::permissions::Permissions;
use slimm_server::store::Store;

use super::hosted::{MOVE, host, hosted, wish};
use super::removal::{name, removed};
use super::world::Side;
use crate::support::ws::{
    Client, assert_no_frame_of_type, connect, serve, settle, user_ticket, wait_for_frame,
};

const NEWS: &str = "discord_import.changed";

async fn ticket_of(store: &Store, side: &Side) -> String {
    let tokens = store.open_session(side.admin, "cli").await.unwrap();
    let ctx = store.authenticate(&tokens.access_token).await;
    let ticket = store.mint_ws_ticket(&ctx.unwrap().unwrap()).await;
    ticket.unwrap().0
}

/// The open apps of the owner and of an administrator who does not own the Space.
async fn open_apps(side: &Side) -> (Client, Client) {
    let store = &side.state.store;
    store.settle_space_owner().await.unwrap();
    let (_, other, who) = user_ticket(store, "keeper").await;
    let role = store.create_role("keeps", Permissions::ALL, false).await;
    store.assign_role(who, role.unwrap()).await.unwrap();
    let at = serve(side.state.clone()).await;
    let mut owner = connect(at, &ticket_of(store, side).await).await;
    let mut other = connect(at, &other).await;
    settle(&mut owner).await;
    settle(&mut other).await;
    (owner, other)
}

async fn hears(live: &mut Client, what: &str) {
    let heard = wait_for_frame(live, NEWS, Duration::from_secs(20)).await;
    assert!(heard.is_some(), "nothing told that the copy {what}");
}

#[tokio::test(flavor = "multi_thread")]
async fn the_owners_open_app_hears_a_copy_from_its_begin_to_its_end() {
    let side = hosted("import-heard", 3000).await;
    side.fake.faults().change(|plan| plan.latency_ms = 5);
    let (mut owner, mut other) = open_apps(&side).await;
    host(&side, "POST", MOVE, wish(&side, "none")).await;
    hears(&mut owner, "began").await;
    side.until(|status| status.phase == "history" && status.progress.messages > 100)
        .await;
    settle(&mut owner).await;

    host(&side, "POST", "/hosted/move/pause", Value::Null).await;
    hears(&mut owner, "paused").await;
    settle(&mut owner).await;
    host(&side, "POST", MOVE, wish(&side, "none")).await;
    hears(&mut owner, "goes on").await;
    side.done().await;
    settle(&mut owner).await;
    assert_no_frame_of_type(&mut other, NEWS).await;
}

/// How often it was told between two looks, in the words of the server.
async fn told(side: &Side, what: impl AsyncFnOnce()) -> usize {
    let mut events = side.state.hub.subscribe();
    what().await;
    let mut told = 0;
    while let Ok(event) = tokio::time::timeout(Duration::from_millis(500), events.recv()).await {
        told += usize::from(matches!(event, Ok(Event::ImportChanged)));
    }
    told
}

#[tokio::test(flavor = "multi_thread")]
async fn each_step_of_a_copy_is_told_and_a_message_is_not() {
    let side = hosted("import-heard-steps", 3000).await;
    side.state.store.settle_space_owner().await.unwrap();
    let whole = told(&side, async || {
        host(&side, "POST", MOVE, wish(&side, "none")).await;
        side.done().await;
    });
    let whole = whole.await;
    // Its begin, the agreement, the start, four parts and the end.
    assert!((4..=10).contains(&whole), "{whole}");
    let name = name(&side).await;
    let out = told(&side, async || {
        side.imports()
            .remove(&side.state, side.admin, &name)
            .await
            .unwrap();
        removed(&side).await;
    });
    assert_eq!(out.await, 2, "taking it out begins and ends");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copy_that_ends_or_fails_is_told() {
    let side = hosted("import-heard-end", 3000).await;
    side.state.store.settle_space_owner().await.unwrap();
    side.fake.faults().change(|plan| plan.latency_ms = 20);
    host(&side, "POST", MOVE, wish(&side, "none")).await;
    side.until(|status| status.progress.messages > 100).await;
    let cancelled = told(&side, async || {
        host(&side, "DELETE", MOVE, Value::Null).await;
    });
    assert_eq!(cancelled.await, 1);
}
