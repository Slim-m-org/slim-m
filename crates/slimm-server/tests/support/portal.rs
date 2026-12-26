// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The real sign-in portal beside a made-up Discord, and a browser that goes through it.

use std::sync::Arc;

use axum::Router;
use slimm_fake_discord::signin::{self, Signin};
use slimm_portal::config::{Config, Settings};
use slimm_portal::{Portal, keys, router};
use url::Url;

pub struct Running {
    pub at: String,
    pub keys: String,
    pub discord: Signin,
}

fn settings(at: &str, keys: &str, discord: &str) -> Settings {
    Settings {
        address: at.to_owned(),
        keys: keys.to_owned(),
        discord_client_id: signin::CLIENT.to_owned(),
        discord_client_secret: signin::SECRET.to_owned(),
        blocked: String::new(),
        trusted_proxy_hops: 1,
        privacy_url: None,
        discord_url: Some(discord.to_owned()),
        local_spaces: Some("on".to_owned()),
    }
}

/// What every test here gets: a portal with one key.
pub async fn run() -> Running {
    run_with(&keys::new_key()).await
}

pub async fn run_with(keys: &str) -> Running {
    let (discord_at, discord) = signin::serve(0).await.unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let at = format!("http://{}", listener.local_addr().unwrap());
    let config = Config::check(settings(&at, keys, &discord_at)).unwrap();
    let app: Router = router(Portal::new(config).unwrap());
    tokio::spawn(async move { axum::serve(listener, app).await });
    Running {
        at,
        keys: keys.to_owned(),
        discord,
    }
}

/// A proof as this portal would sign it, with `claims` of the test's own choice.
pub fn sign(keys: &str, claims: &serde_json::Value) -> String {
    let keys = Arc::new(keys::Keys::read(keys).unwrap());
    keys.sign(claims)
}

fn location(answer: &reqwest::Response) -> Url {
    let to = answer.headers()["location"].to_str().unwrap();
    Url::parse(to).unwrap()
}

pub fn value(url: &Url, name: &str) -> String {
    let mut pairs = url.query_pairs();
    pairs.find(|(key, _)| key == name).unwrap().1.into_owned()
}

/// Goes from the address the server gave to the end, as `person`, and says where the browser lands.
pub async fn agree(start: &str, person: (&str, &str)) -> Url {
    let browser = reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .unwrap();
    let page = browser.get(start).send().await.unwrap();
    assert_eq!(page.status(), 200);
    let cookie = page.headers()["set-cookie"].to_str().unwrap();
    let cookie = cookie.split(';').next().unwrap().to_owned();
    let html = page.text().await.unwrap();
    let from = html.split("name=\"visit\" value=\"").nth(1).unwrap();
    let visit = from.split('"').next().unwrap();
    let at = Url::parse(start).unwrap();
    let go = browser
        .post(at.join("/go").unwrap())
        .header("cookie", &cookie)
        .form(&[("visit", visit)]);
    let away = location(&go.send().await.unwrap());
    assert_eq!(away.path(), "/oauth2/authorize");
    let mut back = Url::parse(&value(&away, "redirect_uri")).unwrap();
    back.query_pairs_mut()
        .append_pair("code", &signin::code(person))
        .append_pair("state", &value(&away, "state"));
    let done = browser.get(back).header("cookie", &cookie);
    location(&done.send().await.unwrap())
}
