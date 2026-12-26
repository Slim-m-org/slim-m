// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Linking Discord through the sign-in portal: the real portal, a made-up Discord, and every
//! way a Space or a stranger could try to turn somebody's yes into something else.

use axum::http::StatusCode;
use axum::{Extension, Router};
use serde_json::{Value, json};
use slimm_fake_discord::signin::PEOPLE;
use slimm_portal::keys::new_key;
use slimm_server::http;
use slimm_server::http::portal_link::PortalLinks;
use slimm_server::store::Store;
use url::Url;

use crate::support;
use support::app::{call_as, json_body, request_bare};
use support::discord_link::{complete, handoff_in, text_body};
use support::portal::{self, Running, agree, sign, value};
use tower::ServiceExt as _;

const HERE: &str = "https://chat.example";
const ELSEWHERE: &str = "https://other.example";
const ANN: (&str, &str) = PEOPLE[0];

struct Space {
    app: Router,
    ada: String,
    bob: String,
    _guard: support::TestDbGuard,
}

async fn token(store: &Store, name: &str) -> String {
    let user = store.create_user(name, name).await.unwrap();
    let session = store.open_session(user.id, "laptop").await;
    session.unwrap().access_token
}

async fn space(at: &str, portal: &str) -> Space {
    let (store, guard) = support::new_store("slimm-portal-link").await;
    let links = PortalLinks::at(portal, at).unwrap();
    Space {
        ada: token(&store, "ada").await,
        bob: token(&store, "bob").await,
        app: http::router(support::app::state(store)).layer(Extension(links)),
        _guard: guard,
    }
}

async fn start(space: &Space) -> String {
    let path = "/me/links/discord/start";
    let (status, body) = call_as(&space.app, "POST", path, &space.ada, None::<Value>).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    body["url"].as_str().unwrap().to_owned()
}

/// The browser arrives at this server with whatever stands behind the `?` of `at`.
async fn arrive(space: &Space, at: &Url) -> (StatusCode, String) {
    let uri = format!("/links/portal/callback?{}", at.query().unwrap());
    let asked = request_bare("GET", &uri, None);
    let page = space.app.clone().oneshot(asked).await.unwrap();
    (page.status(), text_body(page).await)
}

fn with_proof(proof: &str, state: &str) -> Url {
    let values = [("proof", proof), ("state", state)];
    Url::parse_with_params("https://chat.example/links/portal/callback", values).unwrap()
}

/// What the portal would say of Ann in the visit `start` began, for a test to change.
fn claims(running: &Running, start: &str) -> Value {
    let start = Url::parse(start).unwrap();
    let now = std::time::SystemTime::now();
    let now = now.duration_since(std::time::UNIX_EPOCH).unwrap().as_secs();
    json!({ "iss": running.at, "aud": HERE, "service": "discord", "sub": ANN.0,
        "username": ANN.1, "name": null, "state": value(&start, "state"),
        "challenge": value(&start, "challenge"), "iat": now, "exp": now + 120 })
}

#[tokio::test]
async fn a_member_links_discord_through_the_portal() {
    let running = portal::run().await;
    let space = space(HERE, &running.at).await;
    let landed = agree(&start(&space).await, ANN).await;
    assert_eq!(landed.host_str(), Some("chat.example"));
    assert_eq!(landed.path(), "/links/portal/callback");

    let (status, page) = arrive(&space, &landed).await;
    assert_eq!(status, StatusCode::OK, "{page}");
    let done = complete(&space.app, &space.ada, &handoff_in(&page)).await;
    assert_eq!(done.status(), StatusCode::OK);
    let account = json_body(done).await;
    assert_eq!(account["provider"], "discord");
    assert_eq!(account["username"], "ann");
    assert_eq!(account["display_name"], "ann of Discord");
    assert_eq!(running.discord.tokens_out(), 0);
}

#[tokio::test]
async fn the_server_says_that_discord_can_be_linked() {
    let running = portal::run().await;
    let space = space(HERE, &running.at).await;
    let (_, body) = call_as(&space.app, "GET", "/version", &space.ada, None::<Value>).await;
    assert_eq!(body["discord_link_enabled"], true);
}

#[tokio::test]
async fn a_proof_for_one_space_is_worth_nothing_at_another() {
    let running = portal::run().await;
    let (theirs, ours) = (
        space(ELSEWHERE, &running.at).await,
        space(HERE, &running.at).await,
    );
    let kept = value(&agree(&start(&theirs).await, ANN).await, "proof");
    let own_visit = Url::parse(&start(&ours).await).unwrap();
    let (status, _) = arrive(&ours, &with_proof(&kept, &value(&own_visit, "state"))).await;
    assert_eq!(status, StatusCode::BAD_GATEWAY);

    // The other Space shows its own name but carries the visit somebody began here.
    let mut mixed = Url::parse(&start(&ours).await).unwrap();
    let state = value(&mixed, "state");
    let pairs: Vec<(String, String)> = mixed.query_pairs().into_owned().collect();
    let changed = pairs.into_iter().map(|(name, value)| match &*name {
        "space" => (name, ELSEWHERE.to_owned()),
        _ => (name, value),
    });
    let changed: Vec<_> = changed.collect();
    mixed.query_pairs_mut().clear().extend_pairs(changed);
    let landed = agree(mixed.as_str(), PEOPLE[1]).await;
    assert_eq!(landed.host_str(), Some("other.example"));
    let (status, _) = arrive(&ours, &with_proof(&value(&landed, "proof"), &state)).await;
    assert_eq!(status, StatusCode::BAD_GATEWAY);
}

#[tokio::test]
async fn a_proof_works_once() {
    let running = portal::run().await;
    let space = space(HERE, &running.at).await;
    let landed = agree(&start(&space).await, ANN).await;
    assert_eq!(arrive(&space, &landed).await.0, StatusCode::OK);
    assert_eq!(arrive(&space, &landed).await.0, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn whoever_reads_a_proof_or_is_sent_to_the_portal_links_nothing() {
    let running = portal::run().await;
    let space = space(HERE, &running.at).await;
    let landed = agree(&start(&space).await, ANN).await;

    // Bob opens the address first. The page he gets is of no use to his own account.
    let (status, page) = arrive(&space, &landed).await;
    assert_eq!(status, StatusCode::OK);
    let code = handoff_in(&page);
    let by_bob = complete(&space.app, &space.bob, &code).await;
    assert_eq!(by_bob.status(), StatusCode::NOT_FOUND);
    let path = "/me/links";
    for member in [&space.ada, &space.bob] {
        let (_, links) = call_as(&space.app, "GET", path, member, None::<Value>).await;
        assert_eq!(links, json!([]));
    }
}

#[tokio::test]
async fn only_an_exact_proof_counts() {
    let running = portal::run().await;
    let space = space(HERE, &running.at).await;
    let changes = [
        ("iss", json!("https://id.other.example")),
        ("aud", json!(ELSEWHERE)),
        ("aud", json!([HERE, ELSEWHERE])),
        ("service", json!("slack")),
        ("sub", json!("")),
        ("sub", json!("not a number")),
        ("state", json!("another")),
        ("challenge", json!("another")),
        ("exp", json!(1_000)),
        ("iat", json!(99_999_999_999_u64)),
        ("exp", Value::Null),
    ];
    for (name, wrong) in changes {
        let start = start(&space).await;
        let mut told = claims(&running, &start);
        let state = told["state"].as_str().unwrap().to_owned();
        told[name] = wrong;
        let proof = sign(&running.keys, &told);
        let (status, _) = arrive(&space, &with_proof(&proof, &state)).await;
        assert_eq!(status, StatusCode::BAD_GATEWAY, "{name}");
    }

    let start = start(&space).await;
    let told = claims(&running, &start);
    let state = told["state"].as_str().unwrap();
    let proof = sign(&running.keys, &told);
    let (status, _) = arrive(&space, &with_proof(&proof, state)).await;
    assert_eq!(status, StatusCode::OK, "unchanged, it does count");
}

#[tokio::test]
async fn a_proof_with_a_wrong_signature_is_refused() {
    let running = portal::run().await;
    let space = space(HERE, &running.at).await;
    let forge = |told: &Value, how: &str| {
        let good = sign(&running.keys, told);
        let parts: Vec<&str> = good.split('.').collect();
        match how {
            "strange key" => sign(&new_key(), told),
            "no signature" => format!("{}.{}.", parts[0], parts[1]),
            "alg none" => format!("eyJhbGciOiJub25lIn0.{}.", parts[1]),
            "changed" => format!("{}.{}A.{}", parts[0], parts[1], parts[2]),
            "too long" => "a".repeat(5_000),
            _ => String::new(),
        }
    };
    for how in [
        "strange key",
        "no signature",
        "alg none",
        "changed",
        "too long",
        "empty",
    ] {
        let told = claims(&running, &start(&space).await);
        let state = told["state"].as_str().unwrap();
        let (status, page) = arrive(&space, &with_proof(&forge(&told, how), state)).await;
        assert!(!status.is_success(), "{how}: {page}");
    }
}

#[tokio::test]
async fn a_key_change_interrupts_nobody() {
    let (old, new) = (new_key(), new_key());
    let running = portal::run_with(&format!("{old},{new}")).await;
    let space = space(HERE, &running.at).await;
    let landed = agree(&start(&space).await, ANN).await;
    assert_eq!(arrive(&space, &landed).await.0, StatusCode::OK);

    // Two days later the other key signs; a server that read both needs nothing new.
    let told = claims(&running, &start(&space).await);
    let state = told["state"].as_str().unwrap();
    let proof = sign(&format!("{new},{old}"), &told);
    let (status, _) = arrive(&space, &with_proof(&proof, state)).await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn cancelling_and_a_portal_that_is_down_say_so() {
    let running = portal::run().await;
    let space_up = space(HERE, &running.at).await;
    let state = value(&Url::parse(&start(&space_up).await).unwrap(), "state");
    let mut back = with_proof("", &state);
    back.query_pairs_mut()
        .clear()
        .append_pair("error", "cancelled")
        .append_pair("state", &state);
    let (status, page) = arrive(&space_up, &back).await;
    assert_eq!(status, StatusCode::OK);
    assert!(page.contains("cancelled"), "{page}");

    let nobody = space(HERE, "http://127.0.0.1:9").await;
    let path = "/me/links/discord/start";
    let (status, body) = call_as(&nobody.app, "POST", path, &nobody.ada, None::<Value>).await;
    assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE);
    assert_eq!(body["code"], "sign_in_down");
}
