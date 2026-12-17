// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A module's web app under hostile or unlucky conditions (decision 0149): sockets that never say
//! hello, page readers that never finish, and access that changes while people play.

use std::time::Duration;

use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::json;
use slimm_server::http::web_relay::Timing;
use slimm_server::permissions::Permissions;
use tokio_tungstenite::connect_async;
use tower::ServiceExt;

use crate::support;
use support::module_world::{World, world};
use support::wasm_fixtures::{canned_ok_wasm, sha256_hex};
use support::web_app_package::{OTHER_PAGE, admin, good, install, manifest, package};
use support::web_app_world::{Arena, PAGE, arena, ended, install_app, next, vanish};
use support::ws::{connect, ticket_only};

async fn raw(a: &Arena) -> Result<support::ws::Client, tokio_tungstenite::tungstenite::Error> {
    connect_async(format!("ws://{}/web-apps/socket", a.addr))
        .await
        .map(|(ws, _)| ws)
}

#[tokio::test]
async fn sockets_that_never_say_hello_hold_only_their_addresss_share() {
    let a = arena("slimm-wa-pending", 12).await;
    let mut parked = Vec::new();
    for _ in 0..4 {
        parked.push(raw(&a).await.expect("under the per-address share"));
    }
    assert!(raw(&a).await.is_err(), "a fifth silent socket is refused");

    let mut first = parked.remove(0);
    support::web_app_world::send(&mut first, json!({"t": "send"})).await;
    assert_eq!(ended(&mut first).await.as_deref(), Some("bad_ticket"));
    let mut freed = None;
    for _ in 0..40 {
        if let Ok(ws) = raw(&a).await {
            freed = Some(ws);
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert!(
        freed.is_some(),
        "a slot comes back once a hello is answered"
    );
}

#[tokio::test]
async fn a_seated_player_holds_no_pre_hello_slot() {
    let a = arena("slimm-wa-pending-seated", 12).await;
    let people: Vec<_> =
        futures_util::future::join_all(["ann", "bo", "cy", "di", "ed", "flo"].map(|n| a.member(n)))
            .await;
    let mut seated = Vec::new();
    for member in &people {
        seated.push(a.join(member).await);
    }
    assert!(
        raw(&a).await.is_ok(),
        "six players leave the address's share whole"
    );
}

#[tokio::test]
async fn a_relay_hello_flood_leaves_the_chat_socket_usable() {
    let a = arena("slimm-wa-flood", 12).await;
    let mut refused = false;
    for _ in 0..40 {
        match raw(&a).await {
            Ok(mut ws) => {
                support::web_app_world::send(&mut ws, json!({"t": "hello", "v": 1, "ticket": "x"}))
                    .await;
                ended(&mut ws).await;
            }
            Err(_) => {
                refused = true;
                break;
            }
        }
    }
    assert!(
        refused,
        "the relay turns the address away after its failures"
    );

    let ticket = ticket_only(&a.w.store, "zed").await;
    let mut chat = connect(a.addr, &ticket).await;
    chat.close(None).await.unwrap();
}

async fn fetch(w: &World, uri: &str, peer: &str) -> axum::response::Response {
    let mut request = Request::builder()
        .method("GET")
        .uri(uri)
        .header("host", "slim.example")
        .body(Body::empty())
        .unwrap();
    let peer: std::net::SocketAddr = peer.parse().unwrap();
    request
        .extensions_mut()
        .insert(axum::extract::ConnectInfo(peer));
    w.router.clone().oneshot(request).await.unwrap()
}

fn page_uri() -> String {
    format!("/web-apps/arena/{}", sha256_hex(PAGE))
}

#[tokio::test]
async fn many_readers_at_once_all_get_the_page() {
    let a = arena("slimm-wa-page-crowd", 12).await;
    let uri = page_uri();
    let reads = (0..6).map(|i| {
        let (w, uri) = (&a.w, uri.clone());
        async move {
            let response = fetch(w, &uri, &format!("10.0.1.{i}:4000")).await;
            assert_eq!(response.status(), StatusCode::OK);
            axum::body::to_bytes(response.into_body(), usize::MAX)
                .await
                .unwrap()
        }
    });
    for body in futures_util::future::join_all(reads).await {
        assert_eq!(&body[..], PAGE);
    }
}

#[tokio::test]
async fn slow_readers_hold_a_per_address_cap_that_frees_as_they_finish() {
    let a = arena("slimm-wa-page-slow", 12).await;
    let uri = page_uri();
    let mut open = Vec::new();
    for _ in 0..8 {
        let response = fetch(&a.w, &uri, "10.0.2.1:4000").await;
        assert_eq!(response.status(), StatusCode::OK);
        open.push(response);
    }
    let refused = fetch(&a.w, &uri, "10.0.2.1:4001").await;
    assert_eq!(refused.status(), StatusCode::TOO_MANY_REQUESTS);
    assert!(refused.headers().contains_key("retry-after"));

    let other = fetch(&a.w, &uri, "10.0.2.2:4000").await;
    assert_eq!(
        other.status(),
        StatusCode::OK,
        "another address is unaffected"
    );

    let done = open.pop().unwrap();
    let body = axum::body::to_bytes(done.into_body(), usize::MAX)
        .await
        .unwrap();
    assert_eq!(&body[..], PAGE);
    let again = fetch(&a.w, &uri, "10.0.2.1:4002").await;
    assert_eq!(
        again.status(),
        StatusCode::OK,
        "a finished body frees its slot"
    );

    drop(open);
    let after_drop = fetch(&a.w, &uri, "10.0.2.1:4003").await;
    assert_eq!(
        after_drop.status(),
        StatusCode::OK,
        "abandoned bodies free theirs"
    );
}

#[tokio::test]
async fn a_new_install_replaces_the_cached_page() {
    let w = world("slimm-wa-page-fresh").await;
    let token = admin(&w).await;
    install(&w, &token, good(PAGE), Some(&["web.app"])).await;
    w.store.set_module_enabled("arena", true).await.unwrap();
    let old = format!("/web-apps/arena/{}", sha256_hex(PAGE));
    let read = |uri: String| {
        let w = &w;
        async move {
            let response = fetch(w, &uri, "10.0.3.1:1000").await;
            let status = response.status();
            let body = axum::body::to_bytes(response.into_body(), usize::MAX)
                .await
                .unwrap();
            (status, body)
        }
    };
    assert_eq!(read(old.clone()).await.0, StatusCode::OK);

    let wasm = canned_ok_wasm("hello");
    let next_build = package(manifest(&wasm, OTHER_PAGE), &wasm, Some(OTHER_PAGE));
    install(&w, &token, next_build, Some(&["web.app"])).await;
    w.store.set_module_enabled("arena", true).await.unwrap();
    assert_eq!(read(old).await.0, StatusCode::NOT_FOUND);
    let (status, body) = read(format!("/web-apps/arena/{}", sha256_hex(OTHER_PAGE))).await;
    assert_eq!((status, &body[..]), (StatusCode::OK, OTHER_PAGE));

    w.store.set_module_enabled("arena", false).await.unwrap();
    let off = read(format!("/web-apps/arena/{}", sha256_hex(OTHER_PAGE))).await;
    assert_eq!(
        off.0,
        StatusCode::NOT_FOUND,
        "a module turned off serves nothing"
    );
}

#[tokio::test]
async fn the_approval_lapses_when_any_access_rule_changes() {
    type Change = Box<dyn Fn(&mut serde_json::Value)>;
    let changes: Vec<(&str, Change)> = vec![
        (
            "title",
            Box::new(|m| m["web_app"]["title"] = json!("Another Name")),
        ),
        (
            "max_players",
            Box::new(|m| m["web_app"]["max_players"] = json!(30)),
        ),
        (
            "shared_data",
            Box::new(|m| m["web_app"]["shared_data"] = json!(true)),
        ),
        (
            "permission",
            Box::new(|m| {
                m["web_app"].as_object_mut().unwrap().remove("permission");
            }),
        ),
    ];
    for (what, change) in changes {
        let w = world(&format!("slimm-wa-rules-{what}")).await;
        let token = admin(&w).await;
        install(&w, &token, good(PAGE), Some(&["web.app"])).await;
        let wasm = canned_ok_wasm("hello");
        let mut edited = manifest(&wasm, PAGE);
        change(&mut edited);
        let (status, updated) = install(&w, &token, package(edited, &wasm, Some(PAGE)), None).await;
        assert_eq!(status, StatusCode::OK, "{what}: {updated}");
        assert!(
            !updated["approved_host_capabilities"]
                .as_array()
                .unwrap()
                .contains(&json!("web.app")),
            "{what} keeps the approval: {updated}"
        );
    }
}

fn fast_recheck(a: &Arena) {
    a.w.state.dock.web_relay().set_timing(Timing {
        recheck_every: Duration::from_millis(150),
        ..Timing::default()
    });
}

#[tokio::test]
async fn losing_the_channel_mid_game_closes_the_connection() {
    let a = arena("slimm-wa-view", 12).await;
    fast_recheck(&a);
    let (ann, bo) = (a.member("ann").await, a.member("bo").await);
    let (mut stays, _) = a.join(&ann).await;
    let (mut hidden, hw) = a.join(&bo).await;
    next(&mut stays).await;
    a.w.store
        .set_member_overwrite(
            a.channel,
            bo.user,
            Permissions::NONE,
            Permissions::VIEW_CHANNEL,
        )
        .await
        .unwrap();
    assert_eq!(ended(&mut hidden).await.as_deref(), Some("removed"));
    assert_eq!(
        next(&mut stays).await,
        json!({"t": "leave", "id": hw["you"]})
    );
}

#[tokio::test]
async fn losing_the_module_permission_mid_game_closes_the_connection() {
    let a = arena("slimm-wa-perm", 12).await;
    install_app(&a.w, "gated", 12, Some("play")).await;
    fast_recheck(&a);
    let bo = a.member("bo").await;
    let role =
        a.w.store
            .create_role("players", Permissions::NONE, false)
            .await
            .unwrap();
    a.w.store.assign_role(bo.user, role).await.unwrap();
    a.w.store
        .grant_module_permission(role, "gated", "play")
        .await
        .unwrap();
    let (mut playing, _) = a.join_module(&bo, "gated").await;
    a.w.store
        .revoke_module_permission(role, "gated", "play")
        .await
        .unwrap();
    assert_eq!(ended(&mut playing).await.as_deref(), Some("removed"));
}

#[tokio::test]
async fn resuming_while_the_old_connection_is_live_takes_the_seat() {
    let a = arena("slimm-wa-resume-live", 12).await;
    let ann = a.member("ann").await;
    let (mut old, ow) = a.join(&ann).await;
    let mut new = a
        .open_with(json!({"t": "hello", "v": 1, "resume": ow["resume"]}))
        .await;
    let welcome = next(&mut new).await;
    assert_eq!(welcome["you"], ow["you"]);
    assert_eq!(ended(&mut old).await.as_deref(), Some("replaced"));
    assert_eq!(welcome["peers"].as_array().unwrap().len(), 1);
    let mut again = a
        .open_with(json!({"t": "hello", "v": 1, "resume": ow["resume"]}))
        .await;
    assert_eq!(ended(&mut again).await.as_deref(), Some("bad_ticket"));
}

#[tokio::test]
async fn a_lone_host_who_drops_can_resume_and_hosts_again() {
    let a = arena("slimm-wa-lone-host", 12).await;
    let ann = a.member("ann").await;
    let (ws, welcome) = a.join(&ann).await;
    vanish(ws);
    let mut back = a
        .open_with(json!({"t": "hello", "v": 1, "resume": welcome["resume"]}))
        .await;
    let again = next(&mut back).await;
    assert_eq!(again["t"], "welcome", "{again}");
    assert_eq!(again["you"], welcome["you"]);
    assert_eq!(again["host"], welcome["you"]);
    assert_eq!(again["room"], welcome["room"]);
}
