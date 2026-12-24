// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `SLIMM_CLAIM_TOKEN`: only the first registration needs it, and `/version` says when.

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::http::ClaimToken;

use crate::support;
use support::app::call;

const TOKEN: &str = "k2P9-owner-link";

async fn register(router: &Router, username: &str, token: Option<&str>) -> (StatusCode, Value) {
    let mut body = json!({
        "username": username,
        "password": "correct horse battery",
        "device_name": "laptop",
    });
    if let Some(token) = token {
        body["claim_token"] = json!(token);
    }
    call(router, "POST", "/auth/register", None, Some(body)).await
}

async fn needs_token(router: &Router) -> Value {
    let (_, version) = call(router, "GET", "/version", None, None).await;
    version["claim_token_required"].clone()
}

#[tokio::test]
async fn only_the_token_claims_a_fresh_server() {
    let (store, _guard) = support::new_store("slimm-claim-token").await;
    let router = support::app::router(store.clone()).layer(axum::Extension(ClaimToken::new(TOKEN)));
    assert_eq!(needs_token(&router).await, true);

    for offered in [
        None,
        Some(""),
        Some("k2P9-owner-lin"),
        Some("something else"),
    ] {
        let (status, body) = register(&router, "mallory", offered).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{offered:?}: {body}");
        assert_eq!(body["code"], "claim_token_required", "{offered:?}");
    }
    assert!(!store.is_bootstrapped().await.unwrap());

    let (status, body) = register(&router, "ada", Some(TOKEN)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(needs_token(&router).await, false);
}

#[tokio::test]
async fn an_owned_server_never_asks_for_it() {
    let (store, _guard) = support::new_store("slimm-claim-token-owned").await;
    let owner = support::app::register_id(&store, "ada").await;
    store.bootstrap_deployment(owner).await.unwrap();
    let router = support::app::router(store).layer(axum::Extension(ClaimToken::new(TOKEN)));
    assert_eq!(needs_token(&router).await, false);

    let (status, body) = register(&router, "bo", None).await;
    assert_ne!(body["code"], "claim_token_required", "{status}: {body}");
}

#[tokio::test]
async fn a_server_without_the_variable_says_no_token_is_needed() {
    let (store, _guard) = support::new_store("slimm-claim-token-unset").await;
    let router = support::app::router(store);
    assert_eq!(needs_token(&router).await, false);
    let (status, body) = register(&router, "ada", None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

#[test]
fn the_token_is_never_printed_with_the_config() {
    let config = Config {
        claim_token: Some(TOKEN.to_owned()),
        ..Config::default()
    };
    assert!(!format!("{config:?}").contains(TOKEN));
}
