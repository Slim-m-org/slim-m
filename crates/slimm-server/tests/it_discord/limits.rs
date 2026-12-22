// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Signing in, versions, error bodies and rate limits.

use axum::body::Body;
use axum::http::Request;
use serde_json::{Value, json};

use super::world::World;

#[tokio::test]
async fn only_a_bots_own_token_opens_the_door() {
    let world = World::start("tokens").await;
    for token in ["nonsense", &world.app.admin.token, &world.app.member.token] {
        let reply = world.call_as(token, "GET", "/users/@me", Value::Null).await;
        assert_eq!(
            (reply.status.as_u16(), &reply.body["code"]),
            (401, &json!(0))
        );
    }
}

#[tokio::test]
async fn the_versions_libraries_ask_for_answer_alike() {
    let world = World::start("versions").await;
    for at in ["/api", "/api/v6", "/api/v8", "/api/v9", "/api/v10"] {
        let request = Request::get(format!("{at}/users/@me"))
            .header("authorization", format!("Bot {}", world.bot));
        let reply = world.raw(request.body(Body::empty()).unwrap()).await;
        assert_eq!(
            (reply.status.as_u16(), &reply.body["id"]),
            (200, &json!(world.bot_id))
        );
    }
    let reply = world.call("GET", "/no/such/thing", Value::Null).await;
    assert_eq!(
        (reply.status.as_u16(), &reply.body["message"]),
        (404, &json!("404: Not Found"))
    );
}

#[tokio::test]
async fn wrong_fields_are_named_the_way_discord_names_them() {
    let world = World::start("fields").await;
    let path = format!("/channels/{}/messages", world.general);
    let long = json!({"content": "x".repeat(2001)});
    let said = world.refused(("POST", &path), long, 400, 50035).await;
    assert_eq!(
        said["errors"]["content"]["_errors"][0]["code"],
        "BASE_TYPE_MAX_LENGTH"
    );
    world.refused(("POST", &path), json!({}), 400, 50006).await;
    let embeds = json!({"embeds": [{"title": "x".repeat(300)}]});
    let said = world.refused(("POST", &path), embeds, 400, 50035).await;
    assert!(
        said["errors"]["embeds"]["0"]["title"]["_errors"].is_array(),
        "{said}"
    );
}

#[tokio::test]
async fn limits_are_announced_before_they_are_reached() {
    let world = World::start("limits").await;
    let path = format!("/channels/{}/messages", world.general);
    let mut last = u64::MAX;
    for turn in 0..500 {
        let reply = world
            .call("POST", &path, json!({"content": format!("{turn}")}))
            .await;
        let read = |name: &str| reply.headers[name].to_str().unwrap().to_owned();
        assert!(!read("x-ratelimit-bucket").is_empty());
        if reply.status == 429 {
            assert_eq!(last, 0, "the header said there was more");
            assert!(reply.body["retry_after"].as_f64().unwrap() > 0.0);
            assert_eq!(reply.body["global"], false);
            assert!(read("retry-after").parse::<u64>().unwrap() >= 1);
            return;
        }
        assert_eq!(reply.status, 200);
        assert!(read("x-ratelimit-reset-after").parse::<f64>().unwrap() >= 0.0);
        last = read("x-ratelimit-remaining").parse().unwrap();
    }
    panic!("no limit in 500 messages");
}
