// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! "Sign in with Slack" for people who do not exist: the page that asks, and the answer to a code.
//! A code says itself whom it is for, so a test can make any, right or wrong, and its access token
//! is the code, so the question for the names can be answered without keeping anything.

use std::collections::HashMap;
use std::sync::{Mutex, PoisonError};
use std::time::{SystemTime, UNIX_EPOCH};

use axum::extract::Query;
use axum::http::{HeaderMap, StatusCode, header};
use axum::response::{Html, IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Form, Json, Router};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use serde_json::{Value, json};

pub const CLIENT: &str = "1.2";
pub const SECRET: &str = "made-up";
/// Everybody who can sign in on the page: the workspace, the person and what the button says.
const PEOPLE: [(&str, &str, &str); 3] = [
    ("T0HARBOUR", "U0ANN", "Ann of Harbour"),
    ("T0HARBOUR", "U0BEN", "Ben of Harbour"),
    ("T0OTHER", "U0BEN", "Ben of another workspace"),
];
/// The names behind those, as `openid.connect.userInfo` tells them.
const NAMES: [(&str, &str, &str, &str); 3] = [
    ("T0HARBOUR", "U0ANN", "Ann Ashore", "Harbour"),
    ("T0HARBOUR", "U0BEN", "Ben Berth", "Harbour"),
    ("T0OTHER", "U0BEN", "Ben Elsewhere", "Other Works"),
];
/// Longer than the portal and the server wait for names.
const SLOW: std::time::Duration = std::time::Duration::from_secs(6);
/// What tests had Slack say, kept here because a code longer than a real one is turned away.
static TOLD: Mutex<Vec<Value>> = Mutex::new(Vec::new());

/// What Slack would send back for this person in the visit with this nonce.
pub fn code(team: &str, user: &str, nonce: &str) -> String {
    URL_SAFE_NO_PAD.encode(json!([team, user, nonce]).to_string())
}

/// A code whose question for names is answered as `info` says instead: its fields replace those of
/// the usual answer (null takes one away), `status` fails it and `slow` answers too late.
pub fn code_telling(team: &str, user: &str, nonce: &str, info: &Value) -> String {
    let mut told = TOLD.lock().unwrap_or_else(PoisonError::into_inner);
    told.push(info.clone());
    URL_SAFE_NO_PAD.encode(json!([team, user, nonce, told.len() - 1]).to_string())
}

fn told_by(code: &str) -> Option<Value> {
    serde_json::from_slice(&URL_SAFE_NO_PAD.decode(code).ok()?).ok()
}

fn claims(code: &str) -> Option<Value> {
    let told = told_by(code)?;
    let now = SystemTime::now().duration_since(UNIX_EPOCH).ok()?.as_secs();
    Some(json!({
        "iss": "https://slack.com", "sub": told[1], "aud": CLIENT, "nonce": told[2],
        "iat": now, "exp": now + 300, "auth_time": now, "at_hash": "made-up",
        "https://slack.com/team_id": told[0], "https://slack.com/user_id": told[1],
    }))
}

async fn token(Form(asked): Form<HashMap<String, String>>) -> Json<Value> {
    let is = |name: &str, value: &str| asked.get(name).is_some_and(|said| said == value);
    let refused = |error: &str| Json(json!({ "ok": false, "error": error }));
    if !is("client_id", CLIENT) || !is("client_secret", SECRET) {
        return refused("bad_client_secret");
    }
    if !is("grant_type", "authorization_code") || !asked.contains_key("redirect_uri") {
        return refused("invalid_grant_type");
    }
    let code = asked.get("code").map(String::as_str).unwrap_or_default();
    let Some(claims) = claims(code) else {
        return refused("invalid_code");
    };
    let payload = URL_SAFE_NO_PAD.encode(claims.to_string());
    let access = format!("xoxp-{code}");
    Json(
        json!({ "ok": true, "access_token": access, "token_type": "Bearer",
        "id_token": format!("e30.{payload}.c2ln") }),
    )
}

async fn user_info(headers: HeaderMap) -> Response {
    let said = headers.get(header::AUTHORIZATION);
    let said = said.and_then(|said| said.to_str().ok()?.strip_prefix("Bearer xoxp-"));
    let Some(told) = said.and_then(told_by) else {
        return Json(json!({ "ok": false, "error": "invalid_auth" })).into_response();
    };
    let (team, user) = (&told[0], &told[1]);
    let mut answer = json!({ "ok": true, "sub": user,
        "https://slack.com/user_id": user, "https://slack.com/team_id": team });
    let known = NAMES.iter().find(|(t, u, ..)| team == t && user == u);
    if let Some((.., name, workspace)) = known {
        answer["name"] = json!(name);
        answer["https://slack.com/team_name"] = json!(workspace);
    }
    let at = told[3].as_u64().and_then(|at| usize::try_from(at).ok());
    let other = at.and_then(|at| {
        let told = TOLD.lock().unwrap_or_else(PoisonError::into_inner);
        told.get(at).cloned()
    });
    let other = other.unwrap_or_default();
    if let Some(status) = other["status"].as_u64() {
        let status = u16::try_from(status)
            .ok()
            .and_then(|s| StatusCode::from_u16(s).ok());
        return status.unwrap_or(StatusCode::BAD_GATEWAY).into_response();
    }
    if other["slow"] == true {
        tokio::time::sleep(SLOW).await;
    }
    for (key, value) in other.as_object().into_iter().flatten() {
        answer[key] = value.clone();
    }
    Json(answer).into_response()
}

async fn authorize(Query(asked): Query<HashMap<String, String>>) -> Response {
    let get = |name: &str| asked.get(name).cloned().unwrap_or_default();
    let is_right = get("scope") == "openid profile" && get("client_id") == CLIENT;
    if !is_right || get("response_type") != "code" || get("nonce").is_empty() {
        return (StatusCode::BAD_REQUEST, "invalid_arguments").into_response();
    }
    let (back, state, nonce) = (get("redirect_uri"), get("state"), get("nonce"));
    let mut page = "<title>Made-up Slack</title><h1>Made-up Slack</h1>".to_owned();
    for (team, user, name) in PEOPLE {
        let code = code(team, user, &nonce);
        page += &format!("<p><a href=\"{back}?code={code}&state={state}\">{name}</a></p>");
    }
    page += &format!("<p><a href=\"{back}?error=access_denied&state={state}\">Cancel</a></p>");
    Html(page).into_response()
}

pub fn routes() -> Router {
    Router::new()
        .route("/openid/connect/authorize", get(authorize))
        .route("/api/openid.connect.token", post(token))
        .route("/api/openid.connect.userInfo", post(user_info))
}

/// Serves it on a free port of this machine and says where.
pub async fn serve() -> std::io::Result<String> {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
    let address = format!("http://{}", listener.local_addr()?);
    tokio::spawn(async move { axum::serve(listener, routes()).await });
    Ok(address)
}
