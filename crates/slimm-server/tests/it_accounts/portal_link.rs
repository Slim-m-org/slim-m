// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Linking through the sign-in portal: the real portal, a made-up Discord and Slack, and every
//! way a Space or a stranger could try to turn somebody's yes into something else.

use axum::body::Body;
use axum::http::{Request, StatusCode};
use axum::{Extension, Router};
use serde_json::{Value, json};
use slimm_fake_discord::signin::PEOPLE;
use slimm_portal::keys::new_key;
use slimm_server::http;
use slimm_server::http::AppState;
use slimm_server::http::portal_link::PortalLinks;
use slimm_server::store::Store;
use url::Url;

use crate::support;
use support::app::{call_as, json_body, request_bare};
use support::discord_link::{complete, complete_at, handoff_in, text_body};
use support::portal::{self, Running, agree, agree_at_slack, sign, value};
use support::slack_link::{self, with_slack};
use tower::ServiceExt as _;

pub(crate) const HERE: &str = "https://chat.example";
const ELSEWHERE: &str = "https://other.example";
pub(crate) const ANN: (&str, &str) = PEOPLE[0];

pub(crate) struct Space {
    pub(crate) app: Router,
    pub(crate) state: AppState,
    pub(crate) ada: String,
    pub(crate) bob: String,
    pub(crate) pool: sqlx::SqlitePool,
    _guard: support::TestDbGuard,
}

pub(crate) async fn token(store: &Store, name: &str) -> String {
    let user = store.create_user(name, name).await.unwrap();
    let session = store.open_session(user.id, "laptop").await;
    session.unwrap().access_token
}

pub(crate) async fn space(at: &str, portal: &str) -> Space {
    let (store, pool, guard) = support::new_store_with_pool("slimm-portal-link").await;
    let links = PortalLinks::at(portal, at).unwrap();
    links.look().await;
    let state = support::app::state(store.clone());
    Space {
        ada: token(&store, "ada").await,
        bob: token(&store, "bob").await,
        app: http::router(state.clone()).layer(Extension(links)),
        state,
        pool,
        _guard: guard,
    }
}

pub(crate) async fn start(space: &Space) -> String {
    start_of(space, "discord").await
}

pub(crate) async fn start_of(space: &Space, service: &str) -> String {
    let (status, body) = tries(space, service).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    body["url"].as_str().unwrap().to_owned()
}

pub(crate) async fn tries(space: &Space, service: &str) -> (StatusCode, Value) {
    let path = format!("/me/links/{service}/start");
    call_as(&space.app, "POST", &path, &space.ada, None::<Value>).await
}

/// Whether the server tells the app that this service can be linked.
async fn is_offered(space: &Space, service: &str) -> bool {
    let (_, body) = call_as(&space.app, "GET", "/version", &space.ada, None::<Value>).await;
    body[format!("{service}_link_enabled")] == true
}

/// The browser brings what stands behind the `?` of `at`: a proof as a form, a no in the address.
pub(crate) async fn arrive(space: &Space, at: &Url) -> (StatusCode, String) {
    let values = at.query().unwrap().to_owned();
    let path = "/links/portal/callback";
    let asked = match at.query_pairs().any(|(name, _)| name == "proof") {
        true => Request::post(path)
            .header("content-type", "application/x-www-form-urlencoded")
            .header("origin", "null")
            .body(Body::from(values)),
        false => Request::get(format!("{path}?{values}")).body(Body::empty()),
    };
    let page = space.app.clone().oneshot(asked.unwrap()).await.unwrap();
    (page.status(), text_body(page).await)
}

pub(crate) fn with_proof(proof: &str, state: &str) -> Url {
    let values = [("service", "discord"), ("proof", proof), ("state", state)];
    Url::parse_with_params("https://chat.example/links/portal/callback", values).unwrap()
}

/// What the portal would say of Ann in the visit `start` began, for a test to change.
pub(crate) fn claims(running: &Running, start: &str) -> Value {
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
async fn a_name_is_stored_without_what_steers_or_hides() {
    let running = portal::run().await;
    let space = space(HERE, &running.at).await;
    let mut told = claims(&running, &start(&space).await);
    told["username"] = json!("an\u{1b}[2Jn\r\n\t\u{202E}x");
    told["name"] = json!("\u{202E}Ann\u{7}");
    let state = told["state"].as_str().unwrap();
    let at = with_proof(&sign(&running.keys, &told), state);
    let (status, page) = arrive(&space, &at).await;
    assert_eq!(status, StatusCode::OK, "{page}");
    let done = complete(&space.app, &space.ada, &handoff_in(&page)).await;
    let account = json_body(done).await;
    assert_eq!(account["username"], "an[2Jn   x");
    assert_eq!(account["display_name"], "Ann");
}

#[tokio::test]
async fn a_member_links_slack_through_the_portal() {
    let running = portal::run().await;
    let space = space(HERE, &running.at).await;
    assert!(is_offered(&space, "slack").await && is_offered(&space, "discord").await);
    let landed = agree_at_slack(&start_of(&space, "slack").await, ("T0HARBOUR", "U0BEN")).await;
    let (status, page) = arrive(&space, &landed).await;
    assert_eq!(status, StatusCode::OK, "{page}");
    assert!(page.contains("your Slack account"), "{page}");
    let handoff = handoff_in(&page);
    let done = complete_at("slack", &space.app, &space.ada, &handoff).await;
    let account = json_body(done).await;
    assert_eq!(
        (&account["provider"], &account["username"]),
        (&json!("slack"), &json!("U0BEN"))
    );
    assert_eq!(
        (&account["display_name"], &account["workspace"]),
        (&json!("Ben Berth"), &json!("Harbour"))
    );

    // The same identity as through an application of the server's own.
    let own = with_slack(http::router(space.state.clone())).await;
    let (status, why) = slack_link::link(&own, &space.bob, ("T0HARBOUR", "U0BEN")).await;
    assert_eq!(status, StatusCode::CONFLICT, "{why}");
    let (status, _) = slack_link::link(&own, &space.bob, ("T0OTHER", "U0BEN")).await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn a_proof_of_one_service_is_none_of_the_other() {
    let running = portal::run().await;
    let space = space(HERE, &running.at).await;
    let landed = agree(&start(&space).await, ANN).await;
    let as_slack = Url::parse(&landed.as_str().replace("service=discord", "service=slack"));
    let (status, _) = arrive(&space, &as_slack.unwrap()).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    for sub in ["80351110224678912", "T0HARBOUR", ":", "T0:U0:X", "T0 A:U0"] {
        let start = start_of(&space, "slack").await;
        let mut told = claims(&running, &start);
        told["service"] = json!("slack");
        told["sub"] = json!(sub);
        let state = told["state"].as_str().unwrap();
        let at = with_proof(&sign(&running.keys, &told), state);
        let at = Url::parse(&at.as_str().replace("service=discord", "service=slack"));
        let (status, _) = arrive(&space, &at.unwrap()).await;
        assert_eq!(status, StatusCode::BAD_GATEWAY, "{sub}");
    }
}

#[tokio::test]
async fn a_service_the_portal_took_out_is_not_offered_and_the_other_goes_on() {
    let running = portal::run_offering(&new_key(), false).await;
    let space = space(HERE, &running.at).await;
    assert!(is_offered(&space, "discord").await);
    assert!(!is_offered(&space, "slack").await);
    let (status, body) = tries(&space, "slack").await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert!(
        body["error"].as_str().unwrap().contains("This was me"),
        "{body}"
    );
    assert_eq!(tries(&space, "discord").await.0, StatusCode::OK);
}

#[tokio::test]
async fn an_application_of_the_servers_own_goes_before_the_portal() {
    let running = portal::run().await;
    let mut space = space(HERE, &running.at).await;
    space.app = with_slack(space.app).await;
    let to_slack = start_of(&space, "slack").await;
    assert!(!to_slack.starts_with(&running.at), "{to_slack}");
    assert!(start(&space).await.starts_with(&running.at));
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
async fn a_proof_in_the_address_is_not_taken_and_spends_nothing() {
    let running = portal::run().await;
    let space = space(HERE, &running.at).await;
    let landed = agree(&start(&space).await, ANN).await;
    let uri = format!("/links/portal/callback?{}", landed.query().unwrap());
    let asked = request_bare("GET", &uri, None);
    let page = space.app.clone().oneshot(asked).await.unwrap();
    assert_eq!(page.status(), StatusCode::BAD_REQUEST);
    assert_eq!(arrive(&space, &landed).await.0, StatusCode::OK);
}

#[tokio::test]
async fn a_proof_works_once() {
    let running = portal::run().await;
    let space = space(HERE, &running.at).await;
    let landed = agree(&start(&space).await, ANN).await;
    assert_eq!(arrive(&space, &landed).await.0, StatusCode::OK);
    assert_eq!(arrive(&space, &landed).await.0, StatusCode::BAD_REQUEST);

    let landed = agree(&start(&space).await, PEOPLE[1]).await;
    let (a, b, c) = tokio::join!(
        arrive(&space, &landed),
        arrive(&space, &landed),
        arrive(&space, &landed)
    );
    let counted = [a, b, c]
        .into_iter()
        .filter(|page| page.0 == StatusCode::OK);
    assert_eq!(counted.count(), 1, "also when it comes three times at once");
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
        // A new server each time, since a member may start only a few links in a row.
        let space = space(HERE, &running.at).await;
        let start = start(&space).await;
        let mut told = claims(&running, &start);
        let state = told["state"].as_str().unwrap().to_owned();
        told[name] = wrong;
        let proof = sign(&running.keys, &told);
        let (status, _) = arrive(&space, &with_proof(&proof, &state)).await;
        assert_eq!(status, StatusCode::BAD_GATEWAY, "{name}");
    }

    let space = space(HERE, &running.at).await;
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
        .append_pair("service", "discord")
        .append_pair("error", "cancelled")
        .append_pair("state", &state);
    let (status, page) = arrive(&space_up, &back).await;
    assert_eq!(status, StatusCode::OK);
    assert!(page.contains("cancelled"), "{page}");

    let nobody = space(HERE, "http://127.0.0.1:9").await;
    let (status, body) = tries(&nobody, "discord").await;
    assert_eq!(status, StatusCode::BAD_GATEWAY);
    assert_eq!(body["code"], "sign_in_down");
}
