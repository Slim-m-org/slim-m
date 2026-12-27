// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Linking a Slack account, against a made-up Slack. What the link then proves about a copy is in
//! it_spaces/slack_import/linking.rs.

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_fake_slack::signin;
use slimm_server::ids::UserId;
use slimm_server::store::Store;

use crate::support;
use support::app::{call_as, json_body, router};
use support::discord_link::{complete_at, handoff_in, text_body};
use support::slack_link::{REDIRECT, approve, back, get, link, start, with_slack};

const BEN: (&str, &str) = ("T0HARBOUR", "U0BEN");

struct Pair {
    app: Router,
    store: Store,
    ada: UserId,
    ada_token: String,
    bob_token: String,
    _guard: support::TestDbGuard,
}

async fn pair(name: &str) -> Pair {
    let (store, guard) = support::new_store(name).await;
    let ada = store.create_user("ada", "Ada").await.unwrap().id;
    let bob = store.create_user("bob", "Bob").await.unwrap().id;
    let token = async |user| store.open_session(user, "cli").await.unwrap().access_token;
    let (ada_token, bob_token) = (token(ada).await, token(bob).await);
    Pair {
        app: with_slack(router(store.clone())).await,
        store,
        ada,
        ada_token,
        bob_token,
        _guard: guard,
    }
}

async fn mine(app: &Router, token: &str) -> Value {
    call_as(app, "GET", "/me/links", token, None::<Value>)
        .await
        .1
}

#[tokio::test]
async fn no_email_is_asked_for_and_only_the_member_sees_the_link() {
    let one = pair("slack-link").await;
    let sent = start(&one.app, &one.ada_token).await;
    assert_eq!(sent["scope"], "openid profile");
    assert_eq!(sent["response_type"], "code");
    assert_eq!(sent["client_id"], signin::CLIENT);
    assert_eq!(sent["redirect_uri"], REDIRECT);
    assert_ne!(sent["nonce"], sent["state"]);

    let (status, linked) = link(&one.app, &one.ada_token, BEN).await;
    assert_eq!(status, StatusCode::OK, "{linked}");
    assert_eq!(
        (&linked["provider"], &linked["username"]),
        (&json!("slack"), &json!("U0BEN"))
    );
    assert_eq!(
        (&linked["display_name"], &linked["workspace"]),
        (&json!("Ben Berth"), &json!("Harbour"))
    );
    assert_eq!(mine(&one.app, &one.ada_token).await[0]["provider"], "slack");
    let of_ada = format!("/users/{}/links", one.ada);
    let (_, seen) = call_as(&one.app, "GET", &of_ada, &one.bob_token, None::<Value>).await;
    assert_eq!(seen, json!([]));

    let gone = call_as(
        &one.app,
        "DELETE",
        "/me/links/slack",
        &one.ada_token,
        None::<Value>,
    );
    assert_eq!(gone.await.0, StatusCode::NO_CONTENT);
    assert_eq!(mine(&one.app, &one.ada_token).await, json!([]));
}

#[tokio::test]
async fn a_return_that_is_not_of_this_visit_holds_nothing() {
    let one = pair("slack-link-wrong").await;
    let sent = start(&one.app, &one.ada_token).await;
    let other = start(&one.app, &one.ada_token).await;
    let code = |nonce: &str| signin::code(BEN.0, BEN.1, nonce);

    let forged = format!("code={}&state={}", code(&sent["nonce"]), "a".repeat(43));
    assert_eq!(
        back(&one.app, &forged).await.status(),
        StatusCode::BAD_REQUEST
    );
    let unnamed = format!("code={}", code(&sent["nonce"]));
    assert_eq!(
        back(&one.app, &unnamed).await.status(),
        StatusCode::BAD_REQUEST
    );

    // The code of another sign-in, whoever got hold of it.
    let swapped = format!("code={}&state={}", code(&other["nonce"]), sent["state"]);
    let page = back(&one.app, &swapped).await;
    assert_eq!(page.status(), StatusCode::BAD_GATEWAY);
    assert!(!text_body(page).await.contains("slack-link?code="));

    // That spent the state, and so does a visit that went well.
    let right = format!("code={}&state={}", code(&sent["nonce"]), sent["state"]);
    assert_eq!(
        back(&one.app, &right).await.status(),
        StatusCode::BAD_REQUEST
    );
    let right = format!("code={}&state={}", code(&other["nonce"]), other["state"]);
    assert_eq!(back(&one.app, &right).await.status(), StatusCode::OK);
    assert_eq!(
        back(&one.app, &right).await.status(),
        StatusCode::BAD_REQUEST
    );
    assert_eq!(mine(&one.app, &one.ada_token).await, json!([]));
}

#[tokio::test]
async fn whoever_says_no_or_comes_too_late_links_nothing() {
    let one = pair("slack-link-denied").await;
    let sent = start(&one.app, &one.ada_token).await;
    let no = back(
        &one.app,
        &format!("error=access_denied&state={}", sent["state"]),
    )
    .await;
    assert_eq!(no.status(), StatusCode::OK);
    let page = text_body(no).await;
    assert!(page.contains("cancelled") && !page.contains("slack-link?code="));

    let state = "s".repeat(43);
    let late = one.store.create_link_state(one.ada, "slack", &state, 1);
    late.await.unwrap();
    let query = format!("code={}&state={state}", signin::code(BEN.0, BEN.1, "n"));
    assert_eq!(
        back(&one.app, &query).await.status(),
        StatusCode::BAD_REQUEST
    );

    let sent = start(&one.app, &one.ada_token).await;
    let query = format!("code=nonsense&state={}", sent["state"]);
    assert_eq!(
        back(&one.app, &query).await.status(),
        StatusCode::BAD_GATEWAY
    );
}

#[tokio::test]
async fn a_handoff_is_for_the_starter_and_this_service_once() {
    let one = pair("slack-link-handoff").await;
    let handoff = approve(&one.app, &one.ada_token, BEN).await;
    for (service, token) in [("slack", &one.bob_token), ("discord", &one.ada_token)] {
        let refused = complete_at(service, &one.app, token, &handoff).await;
        assert_eq!(refused.status(), StatusCode::NOT_FOUND, "{service}");
    }
    let done = complete_at("slack", &one.app, &one.ada_token, &handoff).await;
    assert_eq!(done.status(), StatusCode::OK);
    let again = complete_at("slack", &one.app, &one.ada_token, &handoff).await;
    assert_eq!(again.status(), StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn of_two_at_once_one_gets_the_account() {
    let one = pair("slack-link-race").await;
    let ada = approve(&one.app, &one.ada_token, BEN).await;
    let bob = approve(&one.app, &one.bob_token, BEN).await;
    let (first, second) = tokio::join!(
        complete_at("slack", &one.app, &one.ada_token, &ada),
        complete_at("slack", &one.app, &one.bob_token, &bob),
    );
    let mut answers = [first.status(), second.status()];
    answers.sort();
    assert_eq!(answers, [StatusCode::OK, StatusCode::CONFLICT]);

    // The same id in another workspace is another person.
    let (status, _) = link(&one.app, &one.bob_token, ("T0OTHER", "U0BEN")).await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn a_server_without_slack_says_so() {
    let one = pair("slack-link-off").await;
    let off = router(one.store.clone());
    let begun = call_as(
        &off,
        "POST",
        "/me/links/slack/start",
        &one.ada_token,
        None::<Value>,
    );
    assert_eq!(begun.await.0, StatusCode::NOT_IMPLEMENTED);
    for (app, is_on) in [(&off, false), (&one.app, true)] {
        let version = json_body(get(app, "/version").await).await;
        assert_eq!(version["slack_link_enabled"], is_on);
    }
    let page = back(&one.app, "").await;
    assert_eq!(page.status(), StatusCode::BAD_REQUEST);
    let page = approve(&one.app, &one.ada_token, BEN).await;
    assert_eq!(
        page.len(),
        25,
        "{}",
        handoff_in(&format!("-link?code={page}"))
    );
}
