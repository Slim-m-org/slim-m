// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! "Sign in with Slack" from beginning to end, against the made-up Slack.

use std::collections::HashMap;

use axum::http::StatusCode;
use axum::response::Response;
use axum::{Extension, Router};
use serde_json::Value;
use slimm_fake_slack::signin;
use slimm_server::http::slack_link::SlackLinks;
use tower::ServiceExt as _;

use super::app::{call_as, json_body, request_bare};
use super::discord_link::{complete_at, handoff_in, text_body};

pub const REDIRECT: &str = "https://slim.example/links/slack/callback";

pub async fn get(app: &Router, uri: &str) -> Response {
    let asked = request_bare("GET", uri, None);
    app.clone().oneshot(asked).await.unwrap()
}

/// `router` with linking to a made-up Slack.
pub async fn with_slack(router: Router) -> Router {
    let at = signin::serve().await.unwrap();
    let app = (signin::CLIENT, signin::SECRET);
    router.layer(Extension(SlackLinks::at(&at, app, REDIRECT).unwrap()))
}

/// What the address that `start` answers carries to Slack.
pub async fn start(app: &Router, token: &str) -> HashMap<String, String> {
    let (status, body) = call_as(app, "POST", "/me/links/slack/start", token, None::<Value>).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let url = url::Url::parse(body["url"].as_str().unwrap()).unwrap();
    assert_eq!(url.path(), "/openid/connect/authorize");
    url.query_pairs().into_owned().collect()
}

pub async fn back(app: &Router, query: &str) -> Response {
    get(app, &format!("/links/slack/callback?{query}")).await
}

/// A visit in which `user` of `team` agrees: the code its last page shows.
pub async fn approve(app: &Router, token: &str, (team, user): (&str, &str)) -> String {
    let sent = start(app, token).await;
    let code = signin::code(team, user, &sent["nonce"]);
    let page = back(app, &format!("code={code}&state={}", sent["state"])).await;
    assert_eq!(page.status(), StatusCode::OK);
    handoff_in(&text_body(page).await)
}

/// The whole way.
pub async fn link(app: &Router, token: &str, who: (&str, &str)) -> (StatusCode, Value) {
    let handoff = approve(app, token, who).await;
    let done = complete_at("slack", app, token, &handoff).await;
    (done.status(), json_body(done).await)
}
