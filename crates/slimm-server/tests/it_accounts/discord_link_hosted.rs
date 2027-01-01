// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Linking on a server that somebody hosts: the host says who came, and nobody else can.

use axum::body::Body;
use axum::http::{Request, StatusCode};
use axum::{Extension, Router};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as BASE64;
use hmac::{Hmac, Mac};
use serde_json::json;
use slimm_server::config::Config;
use slimm_server::http;
use slimm_server::http::linked_accounts::DiscordLinks;
use tower::ServiceExt;

use crate::support;
use support::app::json_body;
use support::discord_link::{complete, handoff_in, text_body};
use support::made_up_host;

const KEY: &str = "mv1.chess.key";

fn statement(key: &str, state: &str) -> String {
    let who = json!({ "id": "80351110224678912", "username": "ada", "global_name": "Ada L", "avatar": null });
    let who = BASE64.encode(json!({ "state": state, "who": who }).to_string());
    let mut mac = Hmac::<sha2::Sha256>::new_from_slice(key.as_bytes()).unwrap();
    mac.update(format!("who.{who}").as_bytes());
    let proof = BASE64.encode(mac.finalize().into_bytes());
    format!("who={who}&proof={proof}")
}

async fn start(app: &Router, token: &str) -> String {
    start_at(app, token, "https://cloud.example/discord/who").await
}

async fn start_at(app: &Router, token: &str, page: &str) -> String {
    let asked =
        Request::post("/me/links/discord/start").header("authorization", format!("Bearer {token}"));
    let response = app
        .clone()
        .oneshot(asked.body(Body::empty()).unwrap())
        .await
        .unwrap();
    let url = json_body(response).await["url"]
        .as_str()
        .unwrap()
        .to_owned();
    let state = url.strip_prefix(&format!("{page}?space=chess&state="));
    state.expect(&url).to_owned()
}

async fn back(app: &Router, query: String) -> axum::response::Response {
    let asked = Request::get(format!("/links/discord/callback?{query}"));
    app.clone()
        .oneshot(asked.body(Body::empty()).unwrap())
        .await
        .unwrap()
}

#[tokio::test]
async fn the_host_says_who_a_member_is_at_discord() {
    let (store, _guard) = support::new_store("discord-link-hosted").await;
    let ada = store.create_user("ada", "Ada").await.unwrap();
    let token = store
        .open_session(ada.id, "laptop")
        .await
        .unwrap()
        .access_token;
    let config = Config {
        move_gate_key: Some(KEY.into()),
        discord_link_url: Some("https://cloud.example/discord/who?space=chess".into()),
        ..Config::default()
    };
    let links = DiscordLinks::new(&config, None).unwrap().unwrap();
    let app = http::router(support::app::state(store)).layer(Extension(links));

    // Not from this host, for another link, and without anything.
    let state = start(&app, &token).await;
    let forged = back(
        &app,
        format!("state={state}&{}", statement("mv1.go.key", &state)),
    )
    .await;
    assert_eq!(forged.status(), StatusCode::BAD_GATEWAY);
    let (first, second) = (start(&app, &token).await, start(&app, &token).await);
    let other = back(&app, format!("state={second}&{}", statement(KEY, &first))).await;
    assert_eq!(other.status(), StatusCode::BAD_GATEWAY);
    let state = start(&app, &token).await;
    let bare = back(&app, format!("state={state}&code=good-code")).await;
    assert_eq!(bare.status(), StatusCode::BAD_REQUEST);

    let state = start(&app, &token).await;
    let good = format!("state={state}&{}", statement(KEY, &state));
    let response = back(&app, good.clone()).await;
    assert_eq!(response.status(), StatusCode::OK);
    let handoff = handoff_in(&text_body(response).await);
    assert_eq!(back(&app, good).await.status(), StatusCode::BAD_REQUEST);
    let done = complete(&app, &token, &handoff).await;
    assert_eq!(done.status(), StatusCode::OK);
    assert_eq!(json_body(done).await["username"], "ada");
}

/// `query` with its proof under the name of the line.
fn on_the_line(query: &str) -> String {
    query.replace("&proof=", "&host_proof=")
}

#[tokio::test]
async fn on_the_line_only_the_hosts_own_proof_counts() {
    let space = made_up_host::hosted("discord-link-line").await;
    let token = &space.owner.token;
    let word = made_up_host::hosts_word();
    let old = made_up_host::GATE_KEY;
    for (key, is_new, wanted) in [
        (old, false, StatusCode::BAD_REQUEST),
        (old, true, StatusCode::BAD_GATEWAY),
        (word.as_str(), false, StatusCode::BAD_REQUEST),
        (word.as_str(), true, StatusCode::OK),
    ] {
        let state = start_at(&space.app, token, "https://host.example/who").await;
        let mut said = statement(key, &state);
        if is_new {
            said = on_the_line(&said);
        }
        let answer = back(&space.app, format!("state={state}&{said}")).await;
        assert_eq!(answer.status(), wanted, "{is_new} {key}");
    }
}
