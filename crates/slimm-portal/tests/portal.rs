// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The portal from outside: what it shows, whom it answers and what it refuses.

use std::sync::Arc;

use axum::Router;
use axum::body::{Body, to_bytes};
use axum::http::{Request, StatusCode, header};
use axum::response::Response;
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use serde_json::{Value, json};
use slimm_fake_discord::signin::{self, PEOPLE, Signin};
use slimm_fake_slack::signin as slack;
use slimm_portal::config::{Config, Settings};
use slimm_portal::{Portal, keys, router};
use tower::ServiceExt as _;
use url::Url;

const PORTAL: &str = "https://id.example";
const SPACE: &str = "https://chat.example";
const STATE: &str = "a-state-of-at-least-thirty-two-letters";

struct Rig {
    app: Router,
    discord: Signin,
}

fn settings(discord: &str, slack_at: &str) -> Settings {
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

async fn rig() -> Rig {
    rig_with(|_| ()).await
}

async fn rig_with(change: fn(&mut Settings)) -> Rig {
    let (at, discord) = signin::serve(0).await.unwrap();
    let mut settings = settings(&at, &slack::serve().await.unwrap());
    change(&mut settings);
    let portal: Arc<Portal> = Portal::new(Config::check(settings).unwrap()).unwrap();
    Rig {
        app: router(portal),
        discord,
    }
}

fn start_at(space: &str) -> String {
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
    async fn ask(&self, request: Request<Body>) -> Response {
        self.app.clone().oneshot(request).await.unwrap()
    }

    async fn get(&self, uri: &str, cookie: &str) -> Response {
        let asked = Request::get(uri).header(header::COOKIE, cookie);
        self.ask(asked.body(Body::empty()).unwrap()).await
    }

    async fn tap(&self, visit: &str, cookie: &str) -> Response {
        let asked = Request::post("/go")
            .header(header::COOKIE, cookie)
            .header(header::CONTENT_TYPE, "application/x-www-form-urlencoded");
        let body = Body::from(format!("visit={visit}"));
        self.ask(asked.body(body).unwrap()).await
    }

    /// Opens the page: the cookie this browser now has, and the value behind its button.
    async fn open(&self) -> (String, String) {
        self.open_at(&start_at(SPACE)).await
    }

    async fn open_at(&self, start: &str) -> (String, String) {
        let page = self.get(start, "").await;
        assert_eq!(page.status(), StatusCode::OK);
        let cookie = page.headers()[header::SET_COOKIE].to_str().unwrap();
        let cookie = cookie.split(';').next().unwrap().to_owned();
        let html = text(page).await;
        let visit = html.split("name=\"visit\" value=\"").nth(1).unwrap();
        (cookie, visit.split('"').next().unwrap().to_owned())
    }

    /// On to Discord: the cookie and the state Discord gets.
    async fn at_discord(&self) -> (String, String) {
        let (cookie, visit) = self.open().await;
        let away = location(&self.tap(&visit, &cookie).await);
        (cookie, value(&away, "state"))
    }

    async fn back(&self, query: &str, state: &str, cookie: &str) -> Response {
        self.get(&format!("/callback?{query}&state={state}"), cookie)
            .await
    }
}

async fn text(response: Response) -> String {
    let bytes = to_bytes(response.into_body(), usize::MAX).await.unwrap();
    String::from_utf8(bytes.to_vec()).unwrap()
}

fn location(response: &Response) -> Url {
    assert_eq!(response.status(), StatusCode::SEE_OTHER);
    Url::parse(response.headers()[header::LOCATION].to_str().unwrap()).unwrap()
}

fn value(url: &Url, name: &str) -> String {
    let mut pairs = url.query_pairs();
    pairs.find(|(key, _)| key == name).unwrap().1.into_owned()
}

fn code() -> String {
    format!("code={}", signin::code(PEOPLE[0]))
}

#[tokio::test]
async fn the_answer_goes_to_the_space_that_was_shown_and_says_only_id_and_name() {
    let rig = rig().await;
    let (cookie, state) = rig.at_discord().await;
    let answer = rig.back(&code(), &state, &cookie).await;
    let landed = location(&answer);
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

fn at_slack() -> String {
    start_at(SPACE).replace("discord", "slack")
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
    let landed = location(
        &rig.back(&code(&value(&away, "nonce")), &state, &cookie)
            .await,
    );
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
    assert_eq!(answer.status(), StatusCode::SEE_OTHER);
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
        "https://bad.example.",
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
    assert!(html.contains("<p class=\"space\">xn--"), "{html}");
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
        assert!(!policy.contains("script-src"), "{policy}");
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
    assert_eq!(first.status(), StatusCode::SEE_OTHER);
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
    let published = text(rig.get("/.well-known/jwks.json", "").await).await;
    let published: Value = serde_json::from_str(&published).unwrap();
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
    assert!(with(|s| s.local_spaces = Some("yes".to_owned())));
}
