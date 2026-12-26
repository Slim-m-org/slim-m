// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What strangers send to the portal, and that everybody else can still use it.

mod rig;

use std::sync::Arc;
use std::sync::atomic::{AtomicU32, Ordering};

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use axum::response::Response;
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use rig::*;
use sha2::{Digest as _, Sha256};
use slimm_portal::Portal;
use slimm_portal::config::Config;

async fn ask_from(rig: &Rig, ip: &str, uri: &str) -> Response {
    let asked = Request::get(uri).header("x-forwarded-for", ip);
    rig.ask(asked.body(Body::empty()).unwrap()).await
}

#[tokio::test]
async fn blocking_works_however_the_address_is_written() {
    let rig = rig_with(|s| {
        s.blocked = "b\u{fc}d.example, dot.example., port.example:443, \
                     https://url.example/, HTTPS://Deep.Url2.example:8443,"
            .to_owned();
    })
    .await;
    let blocked = [
        "https://b\u{fc}d.example",
        "https://xn--bd-xka.example",
        "https://dot.example",
        "https://port.example",
        "https://port.example:8443",
        "https://URL.example",
        "https://chat.url.example",
        "https://a.b.port.example",
        "https://deep.url2.example",
    ];
    for address in blocked {
        let page = rig.get(&start_at(address), "").await;
        assert_eq!(page.status(), StatusCode::BAD_REQUEST, "{address}");
    }
    let others = [
        "https://url2.example",
        "https://other-url.example",
        "https://url.example.net",
    ];
    for (n, address) in others.iter().enumerate() {
        let page = ask_from(&rig, &format!("192.0.2.{n}"), &start_at(address)).await;
        assert_eq!(page.status(), StatusCode::OK, "{address}");
    }
}

#[tokio::test]
async fn nobody_can_use_up_the_visits_of_a_space() {
    let rig = rig().await;
    let form = "application/x-www-form-urlencoded";
    for ip in ["192.0.2.1", "192.0.2.2", "192.0.2.3"] {
        let page = ask_from(&rig, ip, &start_at(SPACE)).await;
        let cookie = page.headers()[header::SET_COOKIE].to_str().unwrap();
        let cookie = cookie.split(';').next().unwrap().to_owned();
        let html = text(page).await;
        let visit = html.split("name=\"visit\" value=\"").nth(1).unwrap();
        let visit = visit.split('"').next().unwrap();
        for _ in 0..40 {
            let asked = Request::post("/go")
                .header("x-forwarded-for", ip)
                .header(header::COOKIE, &cookie)
                .header(header::CONTENT_TYPE, form);
            let body = Body::from(format!("visit={visit}"));
            rig.ask(asked.body(body).unwrap()).await;
        }
    }
    let (cookie, visit) = rig.open().await;
    let away = rig.tap(&visit, &cookie).await;
    assert_eq!(away.status(), StatusCode::SEE_OTHER);
}

#[tokio::test]
async fn one_network_with_many_addresses_turns_nobody_else_away() {
    let rig = rig().await;
    let mut shown = 0;
    for net in 0..2_000 {
        let ip = format!("2001:db8:1:{net:x}::1");
        let page = ask_from(&rig, &ip, &start_at(SPACE)).await;
        shown += usize::from(page.status() == StatusCode::OK);
        ask_from(&rig, &ip, "/callback").await;
    }
    // Twice as many when the minute turned over in between.
    assert!([60, 120].contains(&shown), "{shown}");
    for ip in ["198.51.100.9", "2001:db8:2::1"] {
        let page = ask_from(&rig, ip, &start_at(SPACE)).await;
        assert_eq!(page.status(), StatusCode::OK, "{ip}");
    }
}

#[tokio::test]
async fn one_answer_of_discord_makes_one_proof() {
    let rig = rig().await;
    let (cookie, state) = rig.at_discord().await;
    let code = code();
    let (a, b, c) = tokio::join!(
        rig.back(&code, &state, &cookie),
        rig.back(&code, &state, &cookie),
        rig.back(&code, &state, &cookie)
    );
    let made = [a, b, c].into_iter();
    let made = made.filter(|page| page.status() == StatusCode::OK);
    assert_eq!(made.count(), 1);
}

#[tokio::test]
async fn the_proof_is_in_no_address_and_only_our_own_script_sends_it() {
    let rig = rig().await;
    let (cookie, state) = rig.at_discord().await;
    let page = rig.back(&code(), &state, &cookie).await;
    assert!(!page.headers().contains_key(header::LOCATION));
    let policy = page.headers()[header::CONTENT_SECURITY_POLICY].to_str();
    let policy = policy.unwrap().to_owned();
    assert!(
        policy.contains(&format!("form-action {SPACE};")),
        "{policy}"
    );
    let html = text(page).await;
    let script = html.split("<script>").nth(1).unwrap();
    let script = script.split("</script>").next().unwrap();
    let hash = STANDARD.encode(Sha256::digest(script));
    let only = format!("script-src 'sha256-{hash}';");
    assert!(policy.contains(&only), "{policy}");
    assert!(html.contains("method=\"post\""), "{html}");
    assert!(
        html.contains(">Continue</button>"),
        "without scripts, a tap does it"
    );
}

#[tokio::test]
async fn the_page_shows_whose_address_it_is() {
    let rig = rig().await;
    let long = "https://chat.slim-m.space.evil.example:8443";
    let html = text(rig.get(&start_at(long), "").await).await;
    assert!(
        html.contains("chat.slim-m.space.<strong>evil.example</strong>:8443"),
        "{html}"
    );
}

#[tokio::test]
async fn discord_shows_its_own_question_too() {
    let rig = rig().await;
    let (cookie, visit) = rig.open().await;
    let away = location(&rig.tap(&visit, &cookie).await);
    assert!(away.query_pairs().all(|(name, _)| name != "prompt"));
}

#[tokio::test]
async fn a_line_break_in_an_address_does_nothing() {
    let rig = rig().await;
    for uri in [
        "/start?a=%0d%0aSet-Cookie:x",
        "/callback?state=%0d%0ax&code=x",
    ] {
        let page = rig.get(uri, "").await;
        assert_eq!(page.status(), StatusCode::BAD_REQUEST, "{uri}");
        assert!(!page.headers().contains_key(header::SET_COOKIE), "{uri}");
    }
}

/// A Discord and Slack that want no questions, and how many they got.
async fn busy(retry_after: &'static str) -> (String, Arc<AtomicU32>) {
    let asked = Arc::new(AtomicU32::new(0));
    let counted = asked.clone();
    let app = Router::new().fallback(async move || {
        counted.fetch_add(1, Ordering::Relaxed);
        (
            StatusCode::TOO_MANY_REQUESTS,
            [(header::RETRY_AFTER, retry_after)],
        )
    });
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let at = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, app).await });
    (at, asked)
}

#[tokio::test]
async fn a_service_that_wants_a_pause_gets_it_and_the_other_goes_on() {
    let (at, asked) = busy("90").await;
    let (_, discord) = slimm_fake_discord::signin::serve(0).await.unwrap();
    let config = Config::check(settings(&at, &at)).unwrap();
    let app = slimm_portal::router(Portal::new(config).unwrap());
    let rig = Rig { app, discord };
    let services = [
        ("Discord", start_at(SPACE), at_slack()),
        ("Slack", at_slack(), String::new()),
    ];
    for (n, (label, start, other)) in services.into_iter().enumerate() {
        let (early, early_visit) = rig.open_at(&start).await;
        let (cookie, visit) = rig.open_at(&start).await;
        let state = value(&location(&rig.tap(&visit, &cookie).await), "state");
        let back = rig.back("code=x", &state, &cookie).await;
        let again = rig.back("code=x", &state, &cookie).await;
        let tapped = rig.tap(&early_visit, &early).await;
        for page in [back, again, tapped, rig.get(&start, "").await] {
            assert_eq!(page.status(), StatusCode::SERVICE_UNAVAILABLE);
            let left = page.headers()[header::RETRY_AFTER].to_str().unwrap();
            assert!((80..=90).contains(&left.parse::<u32>().unwrap()), "{left}");
            let html = text(page).await;
            assert!(
                html.contains(&format!("{label} is busy right now")),
                "{html}"
            );
            assert!(html.contains("in 2 minutes"), "{html}");
            assert!(html.contains("This was me"), "{html}");
        }
        let so_far = u32::try_from(n + 1).unwrap();
        assert_eq!(asked.load(Ordering::Relaxed), so_far, "{label} asked once");
        if !other.is_empty() {
            assert_eq!(rig.get(&other, "").await.status(), StatusCode::OK);
        }
    }
}
