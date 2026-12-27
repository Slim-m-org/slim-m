// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Tokens that only look like a proof, a portal that is not what it should be, which addresses
//! both sides take, and what the operator can look up afterwards.

use std::time::Duration;

use axum::http::StatusCode;
use axum::response::{IntoResponse as _, Redirect, Response};
use axum::{Extension, Router};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use hmac::{Hmac, Mac as _};
use serde_json::{Value, json};
use sha2::Sha256;
use slimm_server::http;
use slimm_server::http::linked_accounts::DiscordLinks;
use slimm_server::http::portal_link::PortalLinks;
use url::Url;

use crate::portal_link::{
    ANN, HERE, arrive, claims, space, start, start_of, token, tries, with_proof,
};
use crate::support;
use support::app::call_as;
use support::discord_link::{complete, handoff_in};
use support::portal::{self, agree, agree_at_slack, value};

/// A portal of somebody else's own, which answers everything with this.
async fn hostile(answer: impl Fn() -> Response + Clone + Send + Sync + 'static) -> String {
    let app = Router::new().fallback(async move || answer());
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let at = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, app).await });
    at
}

#[tokio::test]
async fn the_public_key_signs_nothing() {
    let running = portal::run().await;
    let published = reqwest::get(format!("{}/.well-known/jwks.json", running.at));
    let published: Value = published.await.unwrap().json().await.unwrap();
    let key = &published["keys"][0];
    let (kid, x) = (key["kid"].as_str().unwrap(), key["x"].as_str().unwrap());
    let raw = URL_SAFE_NO_PAD.decode(x).unwrap();
    let typ = "slimm-link+jwt";
    for (header, secret) in [
        (json!({ "alg": "HS256", "typ": typ, "kid": kid }), &*raw),
        (
            json!({ "alg": "HS256", "typ": typ, "kid": kid }),
            x.as_bytes(),
        ),
        (json!({ "alg": "EdDSA", "typ": typ, "kid": kid }), &*raw),
        (json!({ "alg": "none", "typ": typ, "kid": kid }), &[]),
        (json!({ "alg": "EdDSA", "typ": "JWT", "kid": kid }), &*raw),
        (
            json!({ "alg": "EdDSA", "typ": typ, "kid": "x", "jwk": { "x": x } }),
            &*raw,
        ),
    ] {
        let space = space(HERE, &running.at).await;
        for length in [32, 64, 0] {
            let told = claims(&running, &start(&space).await);
            let part = |value: &Value| URL_SAFE_NO_PAD.encode(value.to_string());
            let signed = format!("{}.{}", part(&header), part(&told));
            let mut mac = <Hmac<Sha256>>::new_from_slice(secret).unwrap();
            mac.update(signed.as_bytes());
            let tag = mac.finalize().into_bytes();
            let tag: Vec<u8> = tag.iter().cycle().copied().take(length).collect();
            let proof = format!("{signed}.{}", URL_SAFE_NO_PAD.encode(tag));
            let at = with_proof(&proof, told["state"].as_str().unwrap());
            let (status, _) = arrive(&space, &at).await;
            assert_eq!(status, StatusCode::BAD_GATEWAY, "{header} {length}");
        }
    }
}

#[tokio::test]
async fn a_visit_to_the_servers_own_application_takes_no_proof_of_the_portal() {
    let running = portal::run().await;
    let space = space(HERE, &running.at).await;
    let back = "https://chat.example/links/discord/callback";
    let own = DiscordLinks::with_api("client-1", "secret-1", back, "http://127.0.0.1:9");
    let own = http::router(space.state.clone()).layer(Extension(own.unwrap()));
    let path = "/me/links/discord/start";
    let (_, body) = call_as(&own, "POST", path, &space.ada, None::<Value>).await;
    let begun = Url::parse(body["url"].as_str().unwrap()).unwrap();
    let mut at_portal = Url::parse(&format!("{}/start", running.at)).unwrap();
    at_portal
        .query_pairs_mut()
        .append_pair("service", "discord")
        .append_pair("space", HERE)
        .append_pair("state", &value(&begun, "state"))
        .append_pair("challenge", &"c".repeat(43));
    let landed = agree(at_portal.as_str(), ANN).await;
    let (status, _) = arrive(&space, &landed).await;
    assert_eq!(status, StatusCode::BAD_GATEWAY);
}

#[tokio::test]
async fn a_portal_that_sends_elsewhere_or_too_much_is_as_good_as_down() {
    let running = portal::run().await;
    let real = format!("{}/.well-known/jwks.json", running.at);
    let elsewhere = hostile(move || Redirect::temporary(&real).into_response()).await;
    let endless = hostile(|| "a".repeat(5_000_000).into_response()).await;
    for at in [elsewhere, endless] {
        let space = space(HERE, &at).await;
        let (status, body) = tries(&space, "discord").await;
        assert_eq!(status, StatusCode::BAD_GATEWAY, "{body}");
    }
}

#[tokio::test]
async fn somebody_who_hangs_up_does_not_stop_the_next_one() {
    let running = portal::run().await;
    let published = reqwest::get(format!("{}/.well-known/jwks.json", running.at));
    let published = published.await.unwrap().text().await.unwrap();
    let slow = Router::new().fallback(async move || {
        tokio::time::sleep(Duration::from_millis(600)).await;
        published
    });
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let at = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, slow).await });
    let (store, _guard) = support::new_store("slimm-portal-hangs-up").await;
    let state = support::app::state(store.clone());
    let app = http::router(state).layer(Extension(PortalLinks::at(&at, HERE).unwrap()));
    let (ada, bob) = (token(&store, "ada").await, token(&store, "bob").await);
    let ask = |who| call_as(&app, "POST", "/me/links/discord/start", who, None::<Value>);
    let gone = tokio::time::timeout(Duration::from_millis(200), ask(&ada)).await;
    assert!(gone.is_err(), "ada was not that patient");
    tokio::time::sleep(Duration::from_millis(700)).await;
    let (status, body) = ask(&bob).await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

/// The portal's own page is what says which addresses it takes.
#[tokio::test]
async fn the_server_takes_the_addresses_that_the_portal_takes() {
    let running = portal::run().await;
    for (n, (address, is_right)) in [
        ("https://chat.example", true),
        ("https://CHAT.example:443", true),
        ("https://chat.example:8443/", true),
        ("https://b\u{fc}ro.example", true),
        ("http://localhost:8080", true),
        ("http://chat.example", false),
        ("https://10.0.0.5", false),
        ("https://intranet", false),
        ("https://u:p@chat.example", false),
        ("https://chat.example/#x", false),
        ("https://chat.example/app", false),
        ("https://chat.example.", false),
        ("https://a.b;x", false),
        ("chat.example", false),
    ]
    .into_iter()
    .enumerate()
    {
        let ours = PortalLinks::at(&running.at, address).is_ok();
        assert_eq!(ours, is_right, "the server and {address}");
        let mut start = Url::parse(&format!("{}/start", running.at)).unwrap();
        start
            .query_pairs_mut()
            .append_pair("service", "discord")
            .append_pair("space", address)
            .append_pair("state", &"s".repeat(43))
            .append_pair("challenge", &"c".repeat(43));
        let asked = reqwest::Client::new().get(start);
        let page = asked.header("x-forwarded-for", format!("192.0.2.{n}"));
        let theirs = page.send().await.unwrap().status().is_success();
        assert_eq!(theirs, is_right, "the portal and {address}");
    }
}

#[tokio::test]
async fn the_operator_can_list_who_a_portal_vouched_for() {
    let running = portal::run().await;
    let (dir, _files) = support::TestDirGuard::new("slimm-portal-list");
    std::fs::create_dir_all(&dir).unwrap();
    let space = space(HERE, &running.at).await;
    let landed = agree(&start(&space).await, ANN).await;
    let (_, page) = arrive(&space, &landed).await;
    let done = complete(&space.app, &space.ada, &handoff_in(&page)).await;
    assert_eq!(done.status(), StatusCode::OK);
    let begun = start_of(&space, "slack").await;
    let landed = agree_at_slack(&begun, ("T0HARBOUR", "U0BEN")).await;
    assert_eq!(arrive(&space, &landed).await.0, StatusCode::OK);

    let found = space.state.store.portal_proofs_since(0).await.unwrap();
    let found = found
        .iter()
        .map(|one| (&*one.provider, &*one.username, one.linked.as_deref()));
    let expected = [
        ("discord", "ada", Some(ANN.1)),
        // Begun, but the app never finished it.
        ("slack", "ada", None),
    ];
    assert_eq!(found.collect::<Vec<_>>(), expected);

    let path = "/me/links/discord";
    let (status, _) = call_as(&space.app, "DELETE", path, &space.ada, None::<Value>).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let store = &space.state.store;
    let left = store.portal_proofs_since(0).await.unwrap();
    assert_eq!(left.len(), 2, "removing the link does not hide it");
    assert!(left.iter().all(|one| one.external_id.is_none()));
    let later = left[1].proven_at + 1;
    assert!(store.portal_proofs_since(later).await.unwrap().is_empty());

    let ada = store.live_user_id_by_username("ada").await.unwrap();
    store.bootstrap_deployment(ada.unwrap()).await.unwrap();
    let bob = store.live_user_id_by_username("bob").await.unwrap();
    let bob = bob.unwrap();
    store.note_portal_proof(bob, "slack").await.unwrap();
    assert_eq!(store.portal_proofs_since(0).await.unwrap().len(), 3);
    store.delete_account(bob).await.unwrap();
    assert_eq!(store.portal_proofs_since(0).await.unwrap(), left);

    let list = |day: &str| {
        let mut command = tokio::process::Command::new(env!("CARGO_BIN_EXE_slimm-server"));
        command.args(["portal-links", day]).env("SLIMM_PORT", "0");
        command.env("SLIMM_DATABASE_PATH", dir.join("slimm.db"));
        command.output()
    };
    let empty = list("2026-12-01").await.unwrap();
    let said = String::from_utf8_lossy(&empty.stderr).into_owned();
    assert!(empty.status.success(), "{said}");
    assert!(empty.stdout.is_empty());
    assert!(!list("yesterday").await.unwrap().status.success());
}
