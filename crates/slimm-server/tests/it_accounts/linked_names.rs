// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The names that come with a linked Slack account (decision 0169): kept for the member who linked
//! it, shown to nobody else, and never needed for a link to work.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_fake_slack::signin;
use slimm_server::ids::UserId;

use super::portal_link::{arrive, claims, space, start_of, with_proof};
use crate::support;
use support::discord_link::{complete_at, handoff_in, text_body};
use support::exports::{World, account, world};
use support::portal::{self, sign, value};
use support::slack_link::{back, start, with_slack};

const NAME: &str = "NAME-FOR-ADA-ALONE";
const WORKSPACE: &str = "WORKSPACE-FOR-ADA-ALONE";

/// Links U0BEN, with `info` as what Slack says when asked for the names.
async fn link(w: &World, token: &str, info: &Value) -> Value {
    let sent = start(&w.router, token).await;
    let code = signin::code_telling("T0HARBOUR", "U0BEN", &sent["nonce"], info);
    let page = back(&w.router, &format!("code={code}&state={}", sent["state"])).await;
    assert_eq!(page.status(), StatusCode::OK);
    let handoff = handoff_in(&text_body(page).await);
    let done = complete_at("slack", &w.router, token, &handoff).await;
    assert_eq!(done.status(), StatusCode::OK);
    support::app::json_body(done).await
}

fn told() -> Value {
    json!({ "name": NAME, "https://slack.com/team_name": WORKSPACE })
}

fn names(account: &Value) -> (&Value, &Value) {
    (&account["display_name"], &account["workspace"])
}

#[tokio::test]
async fn nobody_but_the_member_is_told_the_names() {
    let (store, _guard) = support::new_store("slimm-linked-names-private").await;
    let mut w = world(store.clone());
    w.router = with_slack(w.router).await;
    let (admin, _) = account(&store, "admin").await;
    let (ada, ada_id) = account(&store, "ada").await;
    let (bob, _) = account(&store, "bob").await;
    let linked = link(&w, &ada, &told()).await;
    assert_eq!(names(&linked), (&json!(NAME), &json!(WORKSPACE)));
    let (_, mine) = w.call("GET", "/me/links", &ada, None).await;
    assert_eq!(names(&mine[0]), (&json!(NAME), &json!(WORKSPACE)));

    for token in [&admin, &bob] {
        for uri in [
            format!("/users/{ada_id}/links"),
            format!("/users/{ada_id}"),
            "/members".to_owned(),
            "/me/links".to_owned(),
        ] {
            let (_, seen) = w.call("GET", &uri, token, None).await;
            let seen = seen.to_string();
            assert!(!seen.contains(NAME), "{uri}: {seen}");
            assert!(!seen.contains(WORKSPACE), "{uri}: {seen}");
        }
    }
    for (token, kind) in [(&admin, "space"), (&admin, "member"), (&bob, "member")] {
        let archive = w.archive(token, kind).await;
        assert!(!archive.contains(NAME), "{kind}");
        assert!(!archive.contains(WORKSPACE), "{kind}");
    }
    let own = w.archive(&ada, "member").await;
    let lines = own.lines("linked_accounts.jsonl");
    assert_eq!(names(&lines[0]), (&json!(NAME), &json!(WORKSPACE)));

    let ada_id = UserId(ada_id.parse().unwrap());
    store.delete_account(ada_id).await.unwrap();
    assert!(store.linked_accounts(ada_id).await.unwrap().is_empty());
}

#[tokio::test]
async fn linking_again_takes_what_slack_says_now() {
    let (store, _guard) = support::new_store("slimm-linked-names-again").await;
    let mut w = world(store.clone());
    w.router = with_slack(w.router).await;
    let (ada, _) = account(&store, "ada").await;
    link(&w, &ada, &told()).await;
    let renamed = json!({ "name": "Ben B", "https://slack.com/team_name": "Quay" });
    let linked = link(&w, &ada, &renamed).await;
    assert_eq!(names(&linked), (&json!("Ben B"), &json!("Quay")));

    let linked = link(&w, &ada, &json!({ "status": 500 })).await;
    assert_eq!(names(&linked), (&Value::Null, &Value::Null));
    assert_eq!(linked["username"], "U0BEN");
    let (_, mine) = w.call("GET", "/me/links", &ada, None).await;
    assert_eq!(names(&mine[0]), (&Value::Null, &Value::Null));
}

/// A visit through the portal whose proof says `change` of a Slack person.
async fn through_portal(change: impl FnOnce(&mut Value)) -> Value {
    let running = portal::run().await;
    let space = space("https://chat.example", &running.at).await;
    let begun = start_of(&space, "slack").await;
    let mut told = claims(&running, &begun);
    told["service"] = json!("slack");
    told["sub"] = json!("T0HARBOUR:U0BEN");
    told["username"] = Value::Null;
    change(&mut told);
    let state = value(&url::Url::parse(&begun).unwrap(), "state");
    let at = with_proof(&sign(&running.keys, &told), &state);
    let at = at.as_str().replace("service=discord", "service=slack");
    let (status, page) = arrive(&space, &url::Url::parse(&at).unwrap()).await;
    assert_eq!(status, StatusCode::OK, "{page}");
    let done = complete_at("slack", &space.app, &space.ada, &handoff_in(&page)).await;
    assert_eq!(done.status(), StatusCode::OK);
    let account = support::app::json_body(done).await;
    let proofs = space.state.store.portal_proofs_since(0).await.unwrap();
    let line = proofs[0].line().unwrap();
    assert!(!line.contains("Harbour"), "{line}");
    account
}

#[tokio::test]
async fn a_proof_of_a_portal_from_before_the_names_still_links() {
    let account = through_portal(|_| ()).await;
    assert_eq!(account["username"], "U0BEN");
    assert_eq!(names(&account), (&Value::Null, &Value::Null));
}

#[tokio::test]
async fn a_proof_with_claims_a_server_does_not_know_still_links() {
    let account = through_portal(|told| {
        told["workspace"] = json!("Harbour");
        told["something_later"] = json!({ "more": 1 });
    })
    .await;
    assert_eq!(names(&account), (&Value::Null, &json!("Harbour")));
}

#[tokio::test]
async fn a_name_in_a_proof_is_stored_without_what_steers_or_hides() {
    let account = through_portal(|told| {
        told["name"] = json!("\u{202E}Ben\u{7}\u{200B}");
        told["workspace"] = json!(format!("Harbour\r\n{}", "x".repeat(500)));
    })
    .await;
    assert_eq!(account["display_name"], "Ben");
    let workspace = account["workspace"].as_str().unwrap();
    assert_eq!(workspace, format!("Harbour  {}", "x".repeat(55)));

    let account = through_portal(|told| {
        told["name"] = json!("\u{200B}\u{3164}");
        told["workspace"] = json!("\u{FE0F} ");
    })
    .await;
    assert_eq!(names(&account), (&Value::Null, &Value::Null));
}
