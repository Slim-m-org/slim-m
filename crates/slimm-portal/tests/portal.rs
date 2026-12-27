// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The portal from outside: what it shows, whom it answers and what it refuses.

mod rig;

use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use rig::*;
use serde_json::{Value, json};
use slimm_fake_discord::signin::PEOPLE;
use slimm_fake_slack::signin as slack;
use slimm_portal::config::{Config, Settings};

#[tokio::test]
async fn the_answer_goes_to_the_space_that_was_shown_and_says_only_id_and_name() {
    let rig = rig().await;
    let (cookie, state) = rig.at_discord().await;
    let answer = rig.back(&code(), &state, &cookie).await;
    let landed = sent(answer).await;
    assert_eq!(landed.origin().ascii_serialization(), SPACE);
    assert_eq!(landed.path(), "/links/portal/callback");
    assert_eq!(value(&landed, "state"), STATE);
    assert_eq!(value(&landed, "service"), "discord");

    let proof = value(&landed, "proof");
    let claims = URL_SAFE_NO_PAD.decode(proof.split('.').nth(1).unwrap());
    let claims: Value = serde_json::from_slice(&claims.unwrap()).unwrap();
    assert_eq!(claims["aud"], SPACE);
    assert_eq!(claims["iss"], PORTAL);
    assert_eq!(claims["sub"], PEOPLE[0].0);
    let lasts = claims["exp"].as_u64().unwrap() - claims["iat"].as_u64().unwrap();
    assert_eq!(lasts, 120);
    assert!(!claims.to_string().contains("never@read.example"));
    assert_eq!(rig.discord.tokens_out(), 0, "the token was given back");
}

#[tokio::test]
async fn slack_says_who_and_in_which_workspace_and_nothing_else() {
    let rig = rig().await;
    let html = text(rig.get(&at_slack(), "").await).await;
    assert!(html.contains("your Slack id and the id of your workspace"));
    assert!(!html.contains("Discord"), "{html}");
    let (cookie, visit) = rig.open_at(&at_slack()).await;
    let away = location(&rig.tap(&visit, &cookie).await);
    assert_eq!(away.path(), "/openid/connect/authorize");
    assert_eq!(value(&away, "scope"), "openid");
    assert_eq!(value(&away, "redirect_uri"), "https://id.example/callback");
    let state = value(&away, "state");
    let code = |nonce: &str| format!("code={}", slack::code("T0HARBOUR", "U0BEN", nonce));

    let other = rig.back(&code("of another visit"), &state, &cookie).await;
    assert_eq!(other.status(), StatusCode::BAD_GATEWAY);
    let words = text(other).await;
    assert!(words.contains("This was me"), "{words}");
    let own = code(&value(&away, "nonce"));
    let landed = sent(rig.back(&own, &state, &cookie).await).await;
    assert_eq!(value(&landed, "service"), "slack");
    let claims = value(&landed, "proof");
    let claims = URL_SAFE_NO_PAD.decode(claims.split('.').nth(1).unwrap());
    let claims: Value = serde_json::from_slice(&claims.unwrap()).unwrap();
    assert_eq!(claims["service"], "slack");
    assert_eq!(claims["sub"], "T0HARBOUR:U0BEN");
    assert_eq!(
        (&claims["username"], &claims["name"]),
        (&Value::Null, &Value::Null)
    );
}

#[tokio::test]
async fn one_service_can_be_taken_out_without_the_other() {
    let rig = rig_with(|s| s.slack = Some("off".to_owned())).await;
    let page = rig.get(&at_slack(), "").await;
    assert_eq!(page.status(), StatusCode::SERVICE_UNAVAILABLE);
    let words = text(page).await;
    assert!(words.contains("Slack is not available here right now"));
    assert!(words.contains("This was me"), "{words}");
    let published = text(rig.get("/.well-known/jwks.json", "").await).await;
    let published: Value = serde_json::from_str(&published).unwrap();
    assert_eq!(published["services"], json!(["discord"]));
    let (cookie, state) = rig.at_discord().await;
    let answer = rig.back(&code(), &state, &cookie).await;
    assert_eq!(value(&sent(answer).await, "service"), "discord");
}

#[tokio::test]
async fn only_a_public_https_space_gets_a_page() {
    let rig = rig().await;
    for wrong in [
        "http://chat.example",
        "https://chat.example/elsewhere",
        "https://chat.example@evil.example",
        "https://192.168.1.5",
        "https://localhost",
        "javascript:alert(1)",
        PORTAL,
        "https://bad.example",
        "https://WORSE.example:8443",
        "https://id.example:8443",
    ] {
        let page = rig.get(&start_at(wrong), "").await;
        assert_eq!(page.status(), StatusCode::BAD_REQUEST, "{wrong}");
        assert!(!text(page).await.contains(wrong), "{wrong}");
    }
    // Another portal, since ten starts a minute are all one caller gets.
    let rig = rig_with(|_| ()).await;
    for uri in [
        "/start",
        "/start?service=slack&space=https://chat.example&state=x&challenge=y",
        &start_at(SPACE).replace("discord", "steam"),
        &format!("{}&space=https://evil.example", start_at(SPACE)),
        &start_at(SPACE).replace(STATE, "short"),
    ] {
        let page = rig.get(uri, "").await;
        assert_eq!(page.status(), StatusCode::BAD_REQUEST, "{uri}");
    }
}

#[tokio::test]
async fn the_page_names_the_address_in_ascii() {
    let rig = rig().await;
    let html = text(rig.get(&start_at("https://ch\u{0430}t.example"), "").await).await;
    assert!(html.contains("<p class=\"space\"><strong>xn--"), "{html}");
    assert!(html.is_ascii());
}

#[tokio::test]
async fn nobody_can_frame_the_page_or_read_where_it_came_from() {
    let rig = rig().await;
    let (cookie, visit) = rig.open().await;
    for answer in [
        rig.get(&start_at(SPACE), "").await,
        rig.tap(&visit, &cookie).await,
        rig.get("/callback", "").await,
    ] {
        let headers = answer.headers();
        let policy = headers[header::CONTENT_SECURITY_POLICY].to_str().unwrap();
        assert!(policy.contains("frame-ancestors 'none'"), "{policy}");
        assert!(policy.contains("script-src 'none'"), "{policy}");
        assert_eq!(headers[header::X_FRAME_OPTIONS], "DENY");
        assert_eq!(headers[header::REFERRER_POLICY], "no-referrer");
        assert_eq!(headers[header::CACHE_CONTROL], "no-store");
    }
    let page = rig.get(&start_at(SPACE), "").await;
    let cookie = page.headers()[header::SET_COOKIE].to_str().unwrap();
    assert!(cookie.starts_with("__Host-portal="), "{cookie}");
    for part in ["Path=/;", "Secure", "HttpOnly", "SameSite=Lax"] {
        assert!(cookie.contains(part), "{cookie}");
    }
}

#[tokio::test]
async fn another_site_cannot_go_on_without_the_persons_tap() {
    let rig = rig().await;
    let (victim, _) = rig.open().await;
    let (mallory, own_visit) = rig.open().await;
    // Mallory's page sends the victim's browser on with a value of Mallory's own visit.
    let forced = rig.tap(&own_visit, &victim).await;
    assert_eq!(forced.status(), StatusCode::BAD_REQUEST);
    assert_eq!(
        rig.tap(&own_visit, "").await.status(),
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        rig.tap("made-up", &victim).await.status(),
        StatusCode::BAD_REQUEST
    );
    // Neither does an answer of Discord count in a browser that did not ask for it.
    let away = location(&rig.tap(&own_visit, &mallory).await);
    let state = value(&away, "state");
    let forced = rig.back(&code(), &state, &victim).await;
    assert_eq!(forced.status(), StatusCode::BAD_REQUEST);
    let skipped = rig.back(&code(), &own_visit, &mallory).await;
    assert_eq!(skipped.status(), StatusCode::BAD_REQUEST);
    // A GET of the button's address does nothing either.
    let got = rig.get(&format!("/go?visit={own_visit}"), &mallory).await;
    assert_eq!(got.status(), StatusCode::METHOD_NOT_ALLOWED);
}

#[tokio::test]
async fn saying_no_at_discord_goes_back_without_a_proof() {
    let rig = rig().await;
    let (cookie, state) = rig.at_discord().await;
    let landed = location(&rig.back("error=access_denied", &state, &cookie).await);
    assert_eq!(value(&landed, "error"), "cancelled");
    assert!(!landed.as_str().contains("proof"));
}

#[tokio::test]
async fn a_code_discord_refuses_ends_on_a_page() {
    let rig = rig().await;
    let (cookie, state) = rig.at_discord().await;
    let first = rig.back(&code(), &state, &cookie).await;
    assert_eq!(first.status(), StatusCode::OK);
    let second = rig.back(&code(), &state, &cookie).await;
    assert_eq!(second.status(), StatusCode::BAD_GATEWAY);
}

#[tokio::test]
async fn one_address_gets_ten_starts_a_minute_and_cannot_make_up_others() {
    let rig = rig().await;
    let ask = async |forwarded: &str| {
        let asked = Request::get(start_at(SPACE)).header("x-forwarded-for", forwarded);
        let answer = rig.ask(asked.body(Body::empty()).unwrap()).await;
        answer.status()
    };
    let mut refused = 0;
    // The first entry is what the caller wrote itself; only the proxy's own counts.
    for made_up in 0..25 {
        let status = ask(&format!("10.0.0.{made_up}, 192.0.2.7")).await;
        refused += usize::from(status == StatusCode::TOO_MANY_REQUESTS);
    }
    assert!(refused >= 5, "{refused}");
    assert_eq!(ask("192.0.2.8").await, StatusCode::OK);
}

#[tokio::test]
async fn the_keys_are_public_and_the_health_check_answers() {
    let rig = rig().await;
    let published = rig.get("/.well-known/jwks.json", "").await;
    assert_eq!(published.headers()[header::CACHE_CONTROL], "no-store");
    let published: Value = serde_json::from_str(&text(published).await).unwrap();
    assert_eq!(published["keys"][0]["crv"], "Ed25519");
    assert_eq!(published["keys"][0]["d"], Value::Null);
    assert_eq!(published["services"], json!(["discord", "slack"]));
    assert_eq!(rig.get("/healthz", "").await.status(), StatusCode::OK);
}

#[test]
fn wrong_settings_stop_the_start() {
    let with = |change: fn(&mut Settings)| {
        let mut given = settings("https://discord.example", "https://slack.example");
        change(&mut given);
        Config::check(given).is_err()
    };
    assert!(!with(|_| ()));
    assert!(with(|s| s.address = "http://id.example".to_owned()));
    assert!(with(|s| s.address = "https://id.example/portal".to_owned()));
    assert!(with(|s| s.keys = String::new()));
    assert!(with(|s| s.discord_client_secret = None));
    assert!(with(|s| s.slack_client_id = Some(" ".to_owned())));
    assert!(with(|s| s.slack = Some("true".to_owned())));
    assert!(with(|s| (s.discord, s.slack) = (None, None)));
    assert!(!with(|s| (s.slack, s.slack_client_id) = (None, None)));
    assert!(with(|s| s.blocked = "https://bad.example/page".to_owned()));
    assert!(with(|s| s.blocked = "good.example, *.example".to_owned()));
    assert!(with(|s| s.local_spaces = Some("yes".to_owned())));
}
