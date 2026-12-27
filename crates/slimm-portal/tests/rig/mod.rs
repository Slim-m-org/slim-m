// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A portal beside a made-up Discord and Slack, and a browser that asks it.
#![allow(dead_code)]

use std::sync::Arc;

use axum::Router;
use axum::body::{Body, to_bytes};
use axum::http::{Request, StatusCode, header};
use axum::response::Response;
use slimm_fake_discord::signin::{self, PEOPLE, Signin};
use slimm_fake_slack::signin as slack;
use slimm_portal::config::{Config, Settings};
use slimm_portal::{Portal, keys, router};
use tower::ServiceExt as _;
use url::Url;

pub const PORTAL: &str = "https://id.example";
pub const SPACE: &str = "https://chat.example";
pub const STATE: &str = "a-state-of-at-least-thirty-two-letters";

pub struct Rig {
    pub app: Router,
    pub discord: Signin,
}

pub fn settings(discord: &str, slack_at: &str) -> Settings {
    Settings {
        address: PORTAL.to_owned(),
        keys: keys::new_key(),
        discord: Some("on".to_owned()),
        discord_client_id: Some(signin::CLIENT.to_owned()),
        discord_client_secret: Some(signin::SECRET.to_owned()),
        slack: Some("on".to_owned()),
        slack_client_id: Some(slack::CLIENT.to_owned()),
        slack_client_secret: Some(slack::SECRET.to_owned()),
        blocked: "bad.example, worse.example".to_owned(),
        trusted_proxy_hops: 1,
        privacy_url: None,
        discord_url: Some(discord.to_owned()),
        slack_url: Some(slack_at.to_owned()),
        local_spaces: None,
    }
}

pub async fn rig() -> Rig {
    rig_with(|_| ()).await
}

pub async fn rig_with(change: fn(&mut Settings)) -> Rig {
    let (at, discord) = signin::serve(0).await.unwrap();
    let mut settings = settings(&at, &slack::serve().await.unwrap());
    change(&mut settings);
    let portal: Arc<Portal> = Portal::new(Config::check(settings).unwrap()).unwrap();
    Rig {
        app: router(portal),
        discord,
    }
}

pub fn start_at(space: &str) -> String {
    let challenge = "c".repeat(43);
    let values = [
        ("service", "discord"),
        ("space", space),
        ("state", STATE),
        ("challenge", &challenge),
    ];
    let url = Url::parse_with_params("https://id.example/start", values).unwrap();
    format!("/start?{}", url.query().unwrap())
}

impl Rig {
    pub async fn ask(&self, request: Request<Body>) -> Response {
        self.app.clone().oneshot(request).await.unwrap()
    }

    pub async fn get(&self, uri: &str, cookie: &str) -> Response {
        let asked = Request::get(uri).header(header::COOKIE, cookie);
        self.ask(asked.body(Body::empty()).unwrap()).await
    }

    pub async fn tap(&self, visit: &str, cookie: &str) -> Response {
        let asked = Request::post("/go")
            .header(header::COOKIE, cookie)
            .header(header::CONTENT_TYPE, "application/x-www-form-urlencoded");
        let body = Body::from(format!("visit={visit}"));
        self.ask(asked.body(body).unwrap()).await
    }

    /// Opens the page: the cookie this browser now has, and the value behind its button.
    pub async fn open(&self) -> (String, String) {
        self.open_at(&start_at(SPACE)).await
    }

    pub async fn open_at(&self, start: &str) -> (String, String) {
        let page = self.get(start, "").await;
        assert_eq!(page.status(), StatusCode::OK);
        let cookie = page.headers()[header::SET_COOKIE].to_str().unwrap();
        let cookie = cookie.split(';').next().unwrap().to_owned();
        let html = text(page).await;
        let visit = html.split("name=\"visit\" value=\"").nth(1).unwrap();
        (cookie, visit.split('"').next().unwrap().to_owned())
    }

    /// On to Discord: the cookie and the state Discord gets.
    pub async fn at_discord(&self) -> (String, String) {
        let (cookie, visit) = self.open().await;
        let away = location(&self.tap(&visit, &cookie).await);
        (cookie, value(&away, "state"))
    }

    pub async fn back(&self, query: &str, state: &str, cookie: &str) -> Response {
        self.get(&format!("/callback?{query}&state={state}"), cookie)
            .await
    }
}

pub async fn text(response: Response) -> String {
    let bytes = to_bytes(response.into_body(), usize::MAX).await.unwrap();
    String::from_utf8(bytes.to_vec()).unwrap()
}

pub fn location(response: &Response) -> Url {
    assert_eq!(response.status(), StatusCode::SEE_OTHER);
    Url::parse(response.headers()[header::LOCATION].to_str().unwrap()).unwrap()
}

pub fn value(url: &Url, name: &str) -> String {
    let mut pairs = url.query_pairs();
    pairs.find(|(key, _)| key == name).unwrap().1.into_owned()
}

pub fn code() -> String {
    format!("code={}", signin::code(PEOPLE[0]))
}

pub fn at_slack() -> String {
    start_at(SPACE).replace("discord", "slack")
}

/// What the browser is told to send to the Space, as an address so a test can read it.
pub async fn sent(response: Response) -> Url {
    assert_eq!(response.status(), StatusCode::OK);
    let html = text(response).await;
    let after = |mark: &str, from: &str| -> String {
        let rest = from.split(mark).nth(1).unwrap();
        rest.split('"').next().unwrap().to_owned()
    };
    let mut to = Url::parse(&after("action=\"", &html)).unwrap();
    for field in html.split("type=\"hidden\"").skip(1) {
        let (name, value) = (after("name=\"", field), after("value=\"", field));
        to.query_pairs_mut().append_pair(&name, &value);
    }
    to
}
