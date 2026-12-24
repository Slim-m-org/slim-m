// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The picture of a webhook and of one post through it: which are taken, who may set them, and
//! that every place a post is shown in carries it beside the name.

use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::http::link_preview::LinkPreviews;
use tower::ServiceExt;
use uuid::Uuid;

use crate::support;
use support::app::{TestApp, json_body_or_null, request, request_bare};

const PICTURE: &str = "https://pictures.example.org/mia.png";

/// As a deployment has it: previews on, and no address inside reached.
fn previews(is_on: bool) -> LinkPreviews {
    let config = Config {
        link_previews: is_on,
        ..Config::default()
    };
    LinkPreviews::new(&config, [7; 32])
}

struct Hook {
    app: TestApp,
    channel: String,
    id: String,
    path: String,
}

async fn hook(name: &str, is_on: bool) -> Hook {
    let app = TestApp::start_with(name, |state| state.link_previews(previews(is_on))).await;
    let channel = app.general_channel().await;
    let body = json!({"channel_id": channel, "label": "alerts"});
    let (status, made) = ask(&app, "POST", "/webhooks", body).await;
    assert_eq!(status, StatusCode::CREATED, "{made}");
    Hook {
        id: made["webhook"]["id"].as_str().unwrap().to_owned(),
        path: made["delivery_path"].as_str().unwrap().to_owned(),
        app,
        channel,
    }
}

async fn ask(app: &TestApp, method: &str, path: &str, body: Value) -> (StatusCode, Value) {
    let body = (!body.is_null()).then_some(body);
    let asked = request(method, path, Some(&app.admin.token), body);
    let reply = app.router.clone().oneshot(asked).await.unwrap();
    (reply.status(), json_body_or_null(reply).await)
}

impl Hook {
    async fn post(&self, body: Value) -> String {
        let path = format!("{}?wait=true", self.path);
        let asked = request("POST", &path, None, Some(body));
        let reply = self.app.router.clone().oneshot(asked).await.unwrap();
        assert_eq!(reply.status(), StatusCode::OK);
        let sent = json_body_or_null(reply).await;
        sent["id"].as_str().unwrap().to_owned()
    }

    async fn messages(&self) -> Value {
        let path = format!("/channels/{}/messages", self.channel);
        ask(&self.app, "GET", &path, Value::Null).await.1
    }

    /// The upload of a picture by whoever has `token`.
    async fn picture_by(&self, token: &str, bytes: Vec<u8>) -> (StatusCode, Value) {
        let asked = Request::post(format!("/webhooks/{}/avatar", self.id))
            .header("authorization", format!("Bearer {token}"))
            .body(Body::from(bytes));
        let reply = self.app.router.clone().oneshot(asked.unwrap()).await;
        let reply = reply.unwrap();
        (reply.status(), json_body_or_null(reply).await)
    }
}

fn png() -> Vec<u8> {
    let mut out = std::io::Cursor::new(Vec::new());
    image::RgbImage::new(4, 4)
        .write_to(&mut out, image::ImageFormat::Png)
        .unwrap();
    out.into_inner()
}

#[tokio::test]
async fn a_post_brings_its_picture_wherever_it_is_shown() {
    let hook = hook("hook-picture", true).await;
    let post = json!({"content": "needle", "username": "Mia", "avatar_url": PICTURE});
    let id = hook.post(post).await;
    let shown = hook.messages().await[0].clone();
    let token = shown["webhook_avatar_token"].clone();
    assert!(token.is_string(), "{shown}");
    assert!(!shown.to_string().contains("example.org"), "{shown}");
    assert_eq!(
        shown["author_display_name"], "alerts",
        "never the account's"
    );

    let pin = format!("/channels/{}/messages/{id}/pin", hook.channel);
    let (status, _) = ask(&hook.app, "PUT", &pin, Value::Null).await;
    assert!(status.is_success(), "{status}");
    let elsewhere = hook.app.create_channel("elsewhere").await;
    let body = json!({"id": Uuid::now_v7(), "content": "", "forwarded_from_id": id});
    let path = format!("/channels/{elsewhere}/messages");
    let (status, forward) = ask(&hook.app, "POST", &path, body).await;
    assert_eq!(status, StatusCode::OK, "{forward}");

    let pins = format!("/channels/{}/pins", hook.channel);
    let (_, pinned) = ask(&hook.app, "GET", &pins, Value::Null).await;
    let (_, found) = ask(&hook.app, "GET", "/search/messages?q=needle", Value::Null).await;
    let (_, passed_on) = ask(&hook.app, "GET", &path, Value::Null).await;
    for place in [&forward, &pinned, &found, &passed_on] {
        let text = place.to_string();
        assert!(text.contains(token.as_str().unwrap()), "{text}");
        assert!(text.contains("\"webhook_username\":\"Mia\""), "{text}");
    }
}

#[tokio::test]
async fn an_address_no_embed_could_show_is_left_out_and_the_post_lands() {
    let hook = hook("hook-picture-wrong", true).await;
    let own = format!("slimm-picture:avatar/{}/1", hook.app.member.id);
    let long = format!("https://example.org/{}.png", "a".repeat(2100));
    for wrong in [
        json!("http://169.254.169.254/latest"),
        json!("http://127.0.0.1:8080/a.png"),
        json!("file:///etc/passwd"),
        json!("not an address"),
        json!(own),
        json!(long),
        json!(5),
        Value::Null,
    ] {
        let post = json!({"content": "x", "username": "Mia", "avatar_url": wrong});
        hook.post(post).await;
        let shown = hook.messages().await[0].clone();
        assert!(shown["webhook_avatar_token"].is_null(), "{wrong}");
        assert_eq!(shown["webhook_username"], "Mia", "{wrong}");
    }
    let kept = "SELECT COUNT(*) FROM webhook_message_pictures";
    let kept: i64 = sqlx::query_scalar(kept)
        .fetch_one(&hook.app.pool)
        .await
        .unwrap();
    assert_eq!(kept, 0, "a later rule could show it");
}

#[tokio::test]
async fn where_no_outside_pictures_are_loaded_a_post_has_none() {
    let hook = hook("hook-picture-off", false).await;
    let post = json!({"content": "x", "avatar_url": PICTURE});
    hook.post(post).await;
    let shown = hook.messages().await[0].clone();
    assert!(shown["webhook_avatar_token"].is_null(), "{shown}");
}

#[tokio::test]
async fn a_repeated_delivery_keeps_the_first_picture_and_a_deleted_post_none() {
    let hook = hook("hook-picture-again", true).await;
    let deliver = async |picture: &str| {
        let embeds = json!([{"title": "x"}]);
        let post =
            json!({"content": "x", "username": "Mia", "avatar_url": picture, "embeds": embeds});
        let mut asked = request("POST", &hook.path, None, Some(post));
        let key = "once".parse().unwrap();
        asked.headers_mut().insert("idempotency-key", key);
        let reply = hook.app.router.clone().oneshot(asked).await.unwrap();
        assert_eq!(reply.status(), StatusCode::NO_CONTENT);
    };
    deliver(PICTURE).await;
    deliver("https://pictures.example.org/other.png").await;
    let pool = &hook.app.pool;
    let kept = "SELECT url FROM webhook_message_pictures";
    let urls: Vec<String> = sqlx::query_scalar(kept).fetch_all(pool).await.unwrap();
    assert_eq!(urls, [PICTURE]);

    let id = hook.messages().await[0]["id"].as_str().unwrap().to_owned();
    let path = format!("/channels/{}/messages/{id}", hook.channel);
    let (status, _) = ask(&hook.app, "DELETE", &path, Value::Null).await;
    assert!(status.is_success(), "{status}");
    let urls: Vec<String> = sqlx::query_scalar(kept).fetch_all(pool).await.unwrap();
    assert!(urls.is_empty(), "{urls:?}");

    deliver(PICTURE).await;
    for table in [
        "webhook_message_pictures",
        "webhook_message_usernames",
        "message_embeds",
    ] {
        let left = format!("SELECT COUNT(*) FROM {table}");
        let left: i64 = sqlx::query_scalar(sqlx::AssertSqlSafe(left))
            .fetch_one(pool)
            .await
            .unwrap();
        assert_eq!(left, 0, "{table} has it back");
    }
}

#[tokio::test]
async fn only_who_manages_webhooks_gives_one_a_picture() {
    let hook = hook("hook-picture-own", false).await;
    let (admin, member) = (&hook.app.admin.token, &hook.app.member.token);
    let (status, _) = hook.picture_by(member, png()).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let (status, _) = hook.picture_by(admin, b"no picture".to_vec()).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);

    let (status, shown) = hook.picture_by(admin, png()).await;
    assert_eq!(status, StatusCode::OK, "{shown}");
    assert!(shown["avatar_updated_at"].is_i64(), "{shown}");
    let path = format!("/users/{}/avatar", shown["user_id"].as_str().unwrap());
    let load = async || {
        let asked = request_bare("GET", &path, Some(member));
        let reply = hook.app.router.clone().oneshot(asked).await.unwrap();
        reply.status()
    };
    assert_eq!(load().await, StatusCode::OK);
    let own = format!("/webhooks/{}/avatar", hook.id);
    let asked = request("DELETE", &own, Some(member), None);
    let refused = hook.app.router.clone().oneshot(asked).await.unwrap();
    assert_eq!(refused.status(), StatusCode::FORBIDDEN);
    // The app sends it again after a lost connection.
    for _ in 0..2 {
        let (status, _) = ask(&hook.app, "DELETE", &own, Value::Null).await;
        assert_eq!(status, StatusCode::NO_CONTENT);
    }
    assert_eq!(load().await, StatusCode::NOT_FOUND);
}
