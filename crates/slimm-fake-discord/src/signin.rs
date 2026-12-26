// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Signing in at the made-up Discord: the page that asks, the token and who it belongs to.
//! A code is `<id>.<name>`, so a test can make one for anybody. It works once.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, PoisonError};

use axum::extract::{Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{Html, IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Form, Json, Router};
use serde_json::json;

pub const CLIENT: &str = "100200300400500600";
pub const SECRET: &str = "a-made-up-secret-of-the-app";
/// Everybody who can sign in on the page.
pub const PEOPLE: [(&str, &str); 2] = [("80351110224678912", "ann"), ("80351110224678913", "ben")];

/// Every token that is out, and every code that was used.
#[derive(Clone, Default)]
pub struct Signin {
    tokens: Arc<Mutex<Vec<String>>>,
    used: Arc<Mutex<Vec<String>>>,
}

type Asked = HashMap<String, String>;

pub fn code((id, name): (&str, &str)) -> String {
    format!("{id}.{name}")
}

fn is(asked: &Asked, name: &str, value: &str) -> bool {
    asked.get(name).is_some_and(|said| said == value)
}

impl Signin {
    /// How many tokens nobody has given back.
    pub fn tokens_out(&self) -> usize {
        self.tokens
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .len()
    }

    fn give(&self, code: &str) -> Option<String> {
        let mut used = self.used.lock().unwrap_or_else(PoisonError::into_inner);
        if !code.contains('.') || used.iter().any(|one| one == code) {
            return None;
        }
        used.push(code.to_owned());
        let token = format!("made-up-{code}");
        let mut tokens = self.tokens.lock().unwrap_or_else(PoisonError::into_inner);
        tokens.push(token.clone());
        Some(token)
    }

    fn knows(&self, token: &str) -> bool {
        let tokens = self.tokens.lock().unwrap_or_else(PoisonError::into_inner);
        tokens.iter().any(|one| one == token)
    }

    fn take_back(&self, token: &str) {
        let mut tokens = self.tokens.lock().unwrap_or_else(PoisonError::into_inner);
        tokens.retain(|one| one != token);
    }
}

async fn token(State(signin): State<Signin>, Form(asked): Form<Asked>) -> Response {
    let is_right = is(&asked, "client_id", CLIENT)
        && is(&asked, "client_secret", SECRET)
        && is(&asked, "grant_type", "authorization_code")
        && asked.contains_key("redirect_uri");
    let given = asked.get("code").filter(|_| is_right);
    match given.and_then(|code| signin.give(code)) {
        Some(token) => {
            Json(json!({ "access_token": token, "token_type": "Bearer", "scope": "identify" }))
                .into_response()
        }
        None => (
            StatusCode::BAD_REQUEST,
            Json(json!({ "error": "invalid_grant" })),
        )
            .into_response(),
    }
}

async fn revoke(State(signin): State<Signin>, Form(asked): Form<Asked>) -> StatusCode {
    if !is(&asked, "client_id", CLIENT) || !is(&asked, "client_secret", SECRET) {
        return StatusCode::UNAUTHORIZED;
    }
    signin.take_back(asked.get("token").map_or("", String::as_str));
    StatusCode::OK
}

async fn me(State(signin): State<Signin>, headers: HeaderMap) -> Response {
    let said = headers.get("authorization").and_then(|v| v.to_str().ok());
    let token = said.and_then(|said| said.strip_prefix("Bearer "));
    let known = token.filter(|token| signin.knows(token));
    let person = known
        .and_then(|token| token.strip_prefix("made-up-"))
        .and_then(|code| code.split_once('.'));
    match person {
        Some((id, name)) => Json(json!({ "id": id, "username": name,
            "global_name": format!("{name} of Discord"), "avatar": null, "email": "never@read.example" }))
        .into_response(),
        None => StatusCode::UNAUTHORIZED.into_response(),
    }
}

async fn authorize(Query(asked): Query<Asked>) -> Response {
    let is_right = is(&asked, "scope", "identify")
        && is(&asked, "client_id", CLIENT)
        && is(&asked, "response_type", "code");
    let (Some(back), Some(state), true) = (asked.get("redirect_uri"), asked.get("state"), is_right)
    else {
        return (StatusCode::BAD_REQUEST, "invalid_request").into_response();
    };
    let mut page = "<title>Made-up Discord</title><h1>Made-up Discord</h1>".to_owned();
    for person in PEOPLE {
        let code = code(person);
        page += &format!(
            "<p><a href=\"{back}?code={code}&state={state}\">{}</a></p>",
            person.1
        );
    }
    page += &format!("<p><a href=\"{back}?error=access_denied&state={state}\">Cancel</a></p>");
    Html(page).into_response()
}

pub fn routes(signin: Signin) -> Router {
    Router::new()
        .route("/oauth2/authorize", get(authorize))
        .route("/api/oauth2/token", post(token))
        .route("/api/oauth2/token/revoke", post(revoke))
        .route("/api/users/@me", get(me))
        .with_state(signin)
}

/// Serves it on this port of this machine, 0 for a free one, and says where.
pub async fn serve(port: u16) -> std::io::Result<(String, Signin)> {
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", port)).await?;
    let address = format!("http://{}", listener.local_addr()?);
    let signin = Signin::default();
    let app = routes(signin.clone());
    tokio::spawn(async move { axum::serve(listener, app).await });
    Ok((address, signin))
}
