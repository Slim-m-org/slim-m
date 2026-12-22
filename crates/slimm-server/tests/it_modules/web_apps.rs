// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A module's web app (decision 0149): the list, session and page routes and the page's headers.

use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::json;
use slimm_server::permissions::Permissions;
use slimm_server::ratelimit::{ProxyTrust, RateLimiter};
use tower::ServiceExt;

use crate::support;
use support::module_world::{World, world, world_with};
use support::wasm_fixtures::sha256_hex;
use support::web_app_package::{OTHER_PAGE, admin, call, good, install};
use support::web_app_world::{PAGE, arena};

async fn playable(
    name: &str,
    permission_held: bool,
) -> (World, String, slimm_server::ids::ChannelId) {
    let w = world(name).await;
    let token = admin(&w).await;
    install(&w, &token, good(PAGE), Some(&["web.app"])).await;
    w.store.set_module_enabled("arena", true).await.unwrap();
    if permission_held {
        let role = w
            .store
            .create_role("players", Permissions::NONE, false)
            .await
            .unwrap();
        w.store.assign_role(w.user.id, role).await.unwrap();
        w.store
            .grant_module_permission(role, "arena", "play")
            .await
            .unwrap();
    }
    let channel = w.store.create_channel("lounge", "text").await.unwrap().id;
    (w, token, channel)
}

#[tokio::test]
async fn the_list_offers_what_the_member_may_play() {
    let (w, _, channel) = playable("slimm-wa-list", true).await;
    let (status, list) = call(
        &w,
        "GET",
        &format!("/channels/{channel}/web-apps"),
        &w.token,
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{list}");
    assert_eq!(
        list,
        json!({"apps": [{"module_id": "arena", "title": "Low Poly Arena", "max_players": 12, "playing": 0, "players": []}]})
    );

    let (w, _, channel) = playable("slimm-wa-list-denied", false).await;
    let (_, list) = call(
        &w,
        "GET",
        &format!("/channels/{channel}/web-apps"),
        &w.token,
        None,
    )
    .await;
    assert_eq!(list, json!({"apps": []}), "no permission, no listing");
}

#[tokio::test]
async fn the_list_skips_disabled_and_unapproved_modules() {
    let (w, _, channel) = playable("slimm-wa-list-off", true).await;
    w.store.set_module_enabled("arena", false).await.unwrap();
    let (_, list) = call(
        &w,
        "GET",
        &format!("/channels/{channel}/web-apps"),
        &w.token,
        None,
    )
    .await;
    assert_eq!(list, json!({"apps": []}));
    w.store.set_module_enabled("arena", true).await.unwrap();
    w.store
        .set_module_host_capabilities("arena", &[])
        .await
        .unwrap();
    let (_, list) = call(
        &w,
        "GET",
        &format!("/channels/{channel}/web-apps"),
        &w.token,
        None,
    )
    .await;
    assert_eq!(list, json!({"apps": []}));
}

#[tokio::test]
async fn a_session_names_the_page_and_the_socket() {
    let (w, _, channel) = playable("slimm-wa-session", true).await;
    let uri = format!("/channels/{channel}/web-apps/arena/sessions");
    let (status, session) = call(&w, "POST", &uri, &w.token, None).await;
    assert_eq!(status, StatusCode::OK, "{session}");
    assert_eq!(
        session["page_path"],
        format!("/web-apps/arena/{}", sha256_hex(PAGE))
    );
    assert_eq!(session["socket_path"], "/web-apps/socket");
    assert!(session["ticket"].as_str().unwrap().len() >= 32);
    assert!(session["expires_at_ms"].as_i64().unwrap() > 0);
    let (_, second) = call(&w, "POST", &uri, &w.token, None).await;
    assert_ne!(session["ticket"], second["ticket"]);
}

#[tokio::test]
async fn a_session_refuses_what_the_member_may_not_open() {
    let (w, token, channel) = playable("slimm-wa-session-refused", false).await;
    let uri = format!("/channels/{channel}/web-apps/arena/sessions");
    let (status, _) = call(&w, "POST", &uri, &w.token, None).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "no module permission");
    let (status, _) = call(&w, "POST", &uri, "not-a-token", None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    let (status, _) = call(
        &w,
        "POST",
        &format!("/channels/{channel}/web-apps/missing/sessions"),
        &token,
        None,
    )
    .await;
    assert_eq!(status, StatusCode::NOT_FOUND);

    w.store.set_module_enabled("arena", false).await.unwrap();
    let (status, _) = call(&w, "POST", &uri, &token, None).await;
    assert_eq!(status, StatusCode::CONFLICT, "disabled");
    w.store.set_module_enabled("arena", true).await.unwrap();
    w.store
        .set_module_host_capabilities("arena", &[])
        .await
        .unwrap();
    let (status, _) = call(&w, "POST", &uri, &token, None).await;
    assert_eq!(status, StatusCode::NOT_FOUND, "unapproved");
}

async fn fetch_page(
    w: &World,
    uri: &str,
    peer: &str,
    headers: &[(&str, &str)],
) -> axum::response::Response {
    let mut builder = Request::builder().method("GET").uri(uri);
    for (name, value) in headers {
        builder = builder.header(*name, *value);
    }
    let mut request = builder.body(Body::empty()).unwrap();
    let peer: std::net::SocketAddr = peer.parse().unwrap();
    request
        .extensions_mut()
        .insert(axum::extract::ConnectInfo(peer));
    w.router.clone().oneshot(request).await.unwrap()
}

fn csp(origin: &str) -> String {
    format!(
        "sandbox allow-scripts allow-pointer-lock; default-src 'none'; script-src 'unsafe-inline' 'wasm-unsafe-eval'; style-src 'unsafe-inline'; img-src data: blob:; media-src data: blob:; font-src data:; worker-src blob:; connect-src {origin}; form-action 'none'; base-uri 'none'; webrtc 'block'"
    )
}

#[tokio::test]
async fn the_page_is_served_under_the_exact_policy_over_http() {
    let (w, _, _) = playable("slimm-wa-page-http", false).await;
    let uri = format!("/web-apps/arena/{}", sha256_hex(PAGE));
    let response = fetch_page(
        &w,
        &uri,
        "127.0.0.1:50000",
        &[("host", "slim.example:8080")],
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let h = response.headers().clone();
    assert_eq!(h["content-type"], "text/html; charset=utf-8");
    assert_eq!(
        h["content-security-policy"],
        csp("ws://slim.example:8080").as_str()
    );
    assert_eq!(
        h["permissions-policy"],
        "camera=(), microphone=(), geolocation=(), display-capture=(), usb=(), serial=(), hid=(), payment=(), clipboard-read=()"
    );
    assert_eq!(h["referrer-policy"], "no-referrer");
    assert_eq!(h["x-content-type-options"], "nosniff");
    assert_eq!(h["cross-origin-resource-policy"], "cross-origin");
    assert_eq!(h["cache-control"], "public, max-age=31536000, immutable");
    assert!(
        h.get("x-frame-options").is_none()
            && !h["content-security-policy"]
                .to_str()
                .unwrap()
                .contains("frame-ancestors")
    );
    let body = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .unwrap();
    assert_eq!(&body[..], PAGE);
}

#[tokio::test]
async fn the_socket_origin_is_secure_only_by_a_trusted_proxys_word() {
    let proxies = ProxyTrust::parse("127.0.0.1").unwrap();
    let w = world_with("slimm-wa-page-https", |b| {
        b.limiter(RateLimiter::with_proxy_trust(1, proxies.clone()))
    })
    .await;
    let token = admin(&w).await;
    install(&w, &token, good(PAGE), Some(&["web.app"])).await;
    w.store.set_module_enabled("arena", true).await.unwrap();
    let uri = format!("/web-apps/arena/{}", sha256_hex(PAGE));
    let secure = [
        ("host", "slim.example"),
        ("x-forwarded-proto", "https"),
        ("x-forwarded-for", "9.9.9.9"),
    ];
    let response = fetch_page(&w, &uri, "127.0.0.1:50000", &secure).await;
    assert_eq!(
        response.headers()["content-security-policy"],
        csp("wss://slim.example").as_str()
    );

    let stranger = fetch_page(&w, &uri, "203.0.113.5:50000", &secure).await;
    assert_eq!(
        stranger.headers()["content-security-policy"],
        csp("ws://slim.example").as_str(),
        "a header from a peer nobody trusts is ignored"
    );
}

#[tokio::test]
async fn a_hostile_host_header_never_reaches_the_policy() {
    let (w, _, _) = playable("slimm-wa-page-host", false).await;
    let uri = format!("/web-apps/arena/{}", sha256_hex(PAGE));
    for host in [
        "a.example; connect-src *",
        "a b",
        "a'b",
        "a.example:99999",
        "",
        "a.example:80:80",
    ] {
        let response = fetch_page(&w, &uri, "127.0.0.1:50000", &[("host", host)]).await;
        assert_eq!(response.status(), StatusCode::BAD_REQUEST, "{host:?}");
    }
    let none = fetch_page(&w, &uri, "127.0.0.1:50000", &[]).await;
    assert_eq!(none.status(), StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn the_page_is_served_only_for_its_stored_build_of_a_live_module() {
    let (w, _, _) = playable("slimm-wa-page-gone", false).await;
    let host = [("host", "slim.example")];
    let right = format!("/web-apps/arena/{}", sha256_hex(PAGE));
    for uri in [
        format!("/web-apps/arena/{}", sha256_hex(OTHER_PAGE)),
        format!("/web-apps/arena/{}", "A".repeat(64)),
        "/web-apps/arena/short".to_owned(),
        format!("/web-apps/missing/{}", sha256_hex(PAGE)),
        format!("/web-apps/BAD%20ID/{}", sha256_hex(PAGE)),
    ] {
        let response = fetch_page(&w, &uri, "127.0.0.1:50000", &host).await;
        assert_eq!(response.status(), StatusCode::NOT_FOUND, "{uri}");
    }
    w.store.set_module_enabled("arena", false).await.unwrap();
    assert_eq!(
        fetch_page(&w, &right, "127.0.0.1:50000", &host)
            .await
            .status(),
        StatusCode::NOT_FOUND
    );
    w.store.set_module_enabled("arena", true).await.unwrap();
    w.store
        .set_module_host_capabilities("arena", &[])
        .await
        .unwrap();
    assert_eq!(
        fetch_page(&w, &right, "127.0.0.1:50000", &host)
            .await
            .status(),
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn the_list_counts_who_is_playing() {
    let a = arena("slimm-wa-playing", 12).await;
    let nia = a.member("ann").await;
    let (_socket, _) = a.join(&nia).await;
    let (status, list) = call(
        &a.w,
        "GET",
        &format!("/channels/{}/web-apps", a.channel),
        &nia.token,
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(list["apps"][0]["playing"], 1);
}

#[tokio::test]
async fn the_list_names_the_players_and_when_the_session_ran() {
    let a = arena("slimm-wa-sessions", 12).await;
    let nia = a.member("ann").await;
    let path = format!("/channels/{}/web-apps", a.channel);
    let (_, idle) = call(&a.w, "GET", &path, &nia.token, None).await;
    assert_eq!(idle["apps"][0]["players"], json!([]));
    assert!(idle["apps"][0].get("started_at").is_none());

    let (mut socket, _) = a.join(&nia).await;
    let (_, live) = call(&a.w, "GET", &path, &nia.token, None).await;
    assert_eq!(live["apps"][0]["players"], json!([nia.user.to_string()]));
    assert!(live["apps"][0]["started_at"].as_i64().unwrap() > 0);
    assert!(live["apps"][0].get("last_ended_at").is_none());

    socket.close(None).await.unwrap();
    for _ in 0..50 {
        let (_, over) = call(&a.w, "GET", &path, &nia.token, None).await;
        if over["apps"][0]["playing"] == 0 && over["apps"][0].get("last_ended_at").is_some() {
            assert_eq!(over["apps"][0]["players"], json!([]));
            assert!(
                over["apps"][0]["last_ended_at"].as_i64() >= over["apps"][0]["started_at"].as_i64()
            );
            return;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    panic!("the room never reported its end");
}

#[tokio::test]
async fn the_list_leaves_out_a_player_who_appears_offline() {
    let a = arena("slimm-wa-hidden", 12).await;
    let nia = a.member("ann").await;
    let bo = a.member("bo").await;
    let path = format!("/channels/{}/web-apps", a.channel);
    a.w.state
        .store
        .set_presence_visibility(nia.user, slimm_server::presence::Visibility::Hidden)
        .await
        .unwrap();
    let (_socket, _) = a.join(&nia).await;

    let (_, other) = call(&a.w, "GET", &path, &bo.token, None).await;
    assert_eq!(other["apps"][0]["players"], json!([]));
    assert_eq!(other["apps"][0]["playing"], 0);
    assert!(other["apps"][0].get("started_at").is_none());

    let (_, own) = call(&a.w, "GET", &path, &nia.token, None).await;
    assert_eq!(own["apps"][0]["players"], json!([nia.user.to_string()]));
    assert!(own["apps"][0]["started_at"].as_i64().unwrap() > 0);
}
