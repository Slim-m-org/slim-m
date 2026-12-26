// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The log of a whole visit holds numbers and nothing of the person, the Space or the address.

use std::io::Write;
use std::sync::{Arc, Mutex};

use axum::body::{Body, to_bytes};
use axum::http::Request;
use slimm_fake_discord::signin;
use slimm_portal::config::{Config, Settings};
use slimm_portal::{Portal, keys, router};
use tower::ServiceExt as _;

#[derive(Clone, Default)]
struct Written(Arc<Mutex<Vec<u8>>>);

impl Write for Written {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        self.0.lock().unwrap().write(bytes)
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

#[tokio::test]
async fn the_log_names_nobody() {
    let written = Written::default();
    let to = written.clone();
    let log = tracing_subscriber::fmt()
        .with_max_level(tracing::Level::TRACE)
        .with_ansi(false)
        .with_writer(move || to.clone());
    log.init();

    // Nobody answers at this address, so the visit also goes through the failing way.
    let config = Config::check(Settings {
        address: "https://id.example".to_owned(),
        keys: keys::new_key(),
        discord: Some("on".to_owned()),
        discord_client_id: Some(signin::CLIENT.to_owned()),
        discord_client_secret: Some(signin::SECRET.to_owned()),
        slack: None,
        slack_client_id: None,
        slack_client_secret: None,
        blocked: String::new(),
        trusted_proxy_hops: 1,
        privacy_url: None,
        discord_url: Some("http://127.0.0.1:9".to_owned()),
        slack_url: None,
        local_spaces: None,
    });
    let portal = Portal::new(config.unwrap()).unwrap();
    let app = router(portal.clone());
    let state = "secret-state-of-a-visit-at-a-space-1234";
    let challenge = "c".repeat(43);
    let start = format!(
        "/start?service=discord&space=https://chat.example&state={state}&challenge={challenge}"
    );
    let ask = async |request: axum::http::request::Builder, body: String| {
        let request = request.header("x-forwarded-for", "192.0.2.7");
        let request = request.body(Body::from(body)).unwrap();
        app.clone().oneshot(request).await.unwrap()
    };
    let page = ask(Request::get(start), String::new()).await;
    let cookie = page.headers()["set-cookie"].to_str().unwrap().to_owned();
    let cookie = cookie.split(';').next().unwrap();
    let html = to_bytes(page.into_body(), usize::MAX).await.unwrap();
    let html = String::from_utf8(html.to_vec()).unwrap();
    let visit = html.split("name=\"visit\" value=\"").nth(1).unwrap();
    let visit = visit.split('"').next().unwrap();
    let go = Request::post("/go")
        .header("cookie", cookie)
        .header("content-type", "application/x-www-form-urlencoded");
    let away = ask(go, format!("visit={visit}")).await;
    let away = away.headers()["location"].to_str().unwrap().to_owned();
    let sent = away.split("state=").nth(1).unwrap();
    let sent = sent.split('&').next().unwrap();
    let back = Request::get(format!("/callback?code=the-code-of-ann&state={sent}"));
    let failed = ask(back.header("cookie", cookie), String::new()).await;
    assert_eq!(failed.status(), 502);
    portal.write_last_numbers();

    let log = String::from_utf8(written.0.lock().unwrap().clone()).unwrap();
    let ours: Vec<&str> = log.lines().filter(|l| l.contains("slimm_portal")).collect();
    let numbers = ours.iter().find(|line| line.contains("visits")).unwrap();
    assert!(numbers.contains("asked=1"), "{numbers}");
    assert!(numbers.contains("failed=1"), "{numbers}");
    for private in [
        "chat.example",
        state,
        "192.0.2.7",
        "the-code-of-ann",
        signin::SECRET,
        cookie,
        "127.0.0.1",
    ] {
        assert!(!ours.join("\n").contains(private), "{private}: {ours:?}");
    }
}
