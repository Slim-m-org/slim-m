// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Signing in, versions, error bodies and rate limits.

use std::time::{Duration, Instant};

use axum::body::Body;
use axum::http::Request;
use serde_json::{Value, json};
use slimm_server::ratelimit::{Class, RateLimiter};

use super::support::app::TestApp;
use super::world::{PLAIN, Reply, World};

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

/// A world whose rate limits the test can move, and the bot's key in them.
async fn limited(name: &str) -> (World, RateLimiter, String) {
    let limiter = RateLimiter::new();
    let shared = limiter.clone();
    let prefix = format!("discord-{name}");
    let app = TestApp::start_with(&prefix, |state| state.limiter(shared)).await;
    let world = World::in_app(app, PLAIN).await;
    let key = format!("u:{}", world.bot_uuid);
    (world, limiter, key)
}

/// Leaves `left` calls, as of an hour from now: until the next call nothing is added to them.
fn leave(limiter: &RateLimiter, class: Class, key: &str, left: f64) {
    let later = Instant::now() + Duration::from_secs(3600);
    let probe = uuid::Uuid::now_v7();
    // A cost above the burst is always refused, which is how the burst is found.
    let fits = |cost: &f64| {
        limiter.check_weighted_at(class, &format!("probe {cost} {probe}"), *cost, later)
    };
    let burst = (1..).map(f64::from).take_while(fits).last();
    assert!(limiter.check_weighted_at(class, key, burst.unwrap() - left, later));
}

fn admitted(limiter: &RateLimiter, class: Class) -> u64 {
    let counts = limiter.counts();
    let found = counts.iter().find(|(one, _)| *one == class);
    found.map_or(0, |(_, counts)| counts.admitted)
}

#[tokio::test]
async fn limits_are_announced_before_they_are_reached() {
    let (world, limiter, key) = limited("limits").await;
    let path = format!("/channels/{}/messages", world.general);
    leave(&limiter, Class::Write, &key, 1.0);
    let reply = world.call("POST", &path, json!({"content": "last"})).await;
    let read = |reply: &Reply, name: &str| reply.headers[name].to_str().unwrap().to_owned();
    assert_eq!(reply.status, 200);
    assert_eq!(read(&reply, "x-ratelimit-remaining"), "0");
    assert!(!read(&reply, "x-ratelimit-bucket").is_empty());
    let until = read(&reply, "x-ratelimit-reset-after").parse::<f64>();
    assert!(until.unwrap() > 0.0);

    leave(&limiter, Class::Write, &key, 0.0);
    let reply = world.call("POST", &path, json!({"content": "over"})).await;
    assert_eq!(reply.status, 429);
    assert!(reply.body["retry_after"].as_f64().unwrap() > 0.0);
    assert_eq!(reply.body["global"], false);
    assert!(read(&reply, "retry-after").parse::<u64>().unwrap() >= 1);
}

#[tokio::test]
async fn a_call_costs_the_same_whether_it_is_refused_or_not() {
    let (world, limiter, key) = limited("door").await;
    let nowhere = "/channels/175928847299117063/messages";
    for (path, status) in [(nowhere, 403), ("/users/@me", 200), ("/no/such", 404)] {
        let before = admitted(&limiter, Class::BotCall);
        let reply = world.call("GET", path, Value::Null).await;
        assert_eq!(reply.status, status);
        let paid = admitted(&limiter, Class::BotCall) - before;
        assert_eq!(paid, u64::from(status != 404), "{path}");
    }
    leave(&limiter, Class::BotCall, &key, 0.0);
    let reply = world.call("GET", nowhere, Value::Null).await;
    assert_eq!(
        (reply.status.as_u16(), &reply.body["global"]),
        (429, &json!(true))
    );
    assert_eq!(reply.headers["x-ratelimit-global"], "true");
}

#[tokio::test]
async fn guessing_tokens_is_limited_by_address() {
    let (world, limiter, _) = limited("guesses").await;
    let hook = format!("/webhooks/{}/bm90IGEgdG9rZW4", world.bot_id);
    let bad = world.call("POST", &hook, json!({"content": "x"})).await;
    assert_eq!(bad.status, 404);
    leave(&limiter, Class::BotRefusal, "ip:unknown", 0.0);
    let more = world.call("POST", &hook, json!({"content": "x"})).await;
    assert_eq!(more.status, 429);
    leave(&limiter, Class::BotRefusal, "ip:unknown", 0.0);
    let more = world
        .call_as("nonsense", "GET", "/users/@me", Value::Null)
        .await;
    assert_eq!(more.status, 429);
    assert_eq!(
        world.call("GET", "/users/@me", Value::Null).await.status,
        200
    );
}

/// What the server looks up for itself to make one answer is not on the bot's account.
#[tokio::test]
async fn a_send_is_charged_as_one_write_and_no_read() {
    let (world, limiter, _) = limited("lookups").await;
    let said = world.person_says(&world.app.member.token, "hello").await;
    let to = super::world::number(said["id"].as_str().unwrap());
    let before = [Class::Write, Class::AuthedRead].map(|class| admitted(&limiter, class));
    world
        .say(json!({"content": "hi <@1>", "message_reference": {"message_id": to}}))
        .await;
    let after = [Class::Write, Class::AuthedRead].map(|class| admitted(&limiter, class));
    assert_eq!([after[0] - before[0], after[1] - before[1]], [1, 0]);
}
