// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot that leaves, and the answers for what slim-m has no counterpart for.

use serde_json::{Value, json};
use slimm_server::ratelimit::{Class, RateLimiter};
use uuid::Uuid;

use super::interactions::{Stage, button, stage};
use super::limits::leave as leave_budget;
use super::socket::{EVERYTHING, Live, listen};
use super::support::app::{TestApp, call};
use super::world::{PLAIN, World, make_bot};

#[tokio::test]
async fn a_bot_that_leaves_is_told_so_and_its_token_ends() {
    let world = World::start("leave").await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let path = format!("/users/@me/guilds/{}", world.guild);
    world
        .refused(("DELETE", "/users/@me/guilds/1"), Value::Null, 404, 10004)
        .await;
    let reply = world.call("DELETE", &path, Value::Null).await;
    assert_eq!(reply.status.as_u16(), 204);
    let told = live.next("GUILD_DELETE").await;
    assert_eq!(told, json!({"id": world.guild, "unavailable": false}));
    let after = world.call("GET", "/users/@me", Value::Null).await;
    assert_eq!(after.status.as_u16(), 401);

    // The owner has it back with a new token.
    let again = format!("/bots/{}/token", world.bot_uuid);
    let admin = &world.app.admin.token;
    let made = world.native(admin, "POST", &again, json!({})).await;
    let token = made["token"].as_str().unwrap();
    let back = world.call_as(token, "GET", "/users/@me", Value::Null).await;
    assert_eq!(back.body["id"], json!(world.bot_id));
}

/// Turning itself off is all a bot without rights may do to a bot.
#[tokio::test]
async fn a_bot_turns_off_only_itself() {
    let world = World::start("leave-others").await;
    let (_, other) = make_bot(&world.app, "other", PLAIN).await;
    let router = &world.app.router;
    let off = |id: &str| format!("/bots/{id}/revoke");
    let bot = Some(world.bot.as_str());
    let (status, _) = call(router, "POST", &off(&other), bot, None).await;
    assert_eq!(status.as_u16(), 403);
    let member = Some(world.app.member.token.as_str());
    let own = off(&world.app.member.id.to_string());
    let (status, _) = call(router, "POST", &own, member, None).await;
    assert_eq!(status.as_u16(), 404, "a person is no bot to turn off");
    let (status, _) = call(router, "POST", &off(&world.bot_uuid), bot, None).await;
    assert_eq!(status.as_u16(), 204);
}

#[tokio::test]
async fn what_slim_m_lacks_is_said_in_words() {
    let world = World::start("never").await;
    let rules = format!("/guilds/{}/auto-moderation/rules", world.guild);
    assert_eq!(world.get(&rules).await, json!([]));
    let said = world.refused(("POST", &rules), json!({}), 403, 0).await;
    let said = said["message"].as_str().unwrap();
    assert!(said.contains("does not scan messages"), "{said}");
    let elsewhere = ("GET", "/guilds/1/auto-moderation/rules");
    world.refused(elsewhere, Value::Null, 404, 10004).await;
    let nobody = world.call_as("nobody", "GET", &rules, Value::Null).await;
    assert_eq!(nobody.status.as_u16(), 401);
}

#[tokio::test]
async fn a_bot_sees_its_own_application_only() {
    let world = World::start("own-app").await;
    let own = world.get(&format!("/applications/{}", world.bot_id)).await;
    assert_eq!(own, world.get("/applications/@me").await);
    let other = format!("/applications/{}", world.member_number());
    world
        .refused(("GET", &other), Value::Null, 404, 10002)
        .await;
    let regions = world.get("/voice/regions").await;
    assert_eq!(regions[0]["optimal"], true);
}

/// A leaving the server refuses has not happened, so nothing says that it did.
#[tokio::test]
async fn a_bot_that_may_not_leave_yet_is_not_told_that_it_left() {
    let limiter = RateLimiter::new();
    let shared = limiter.clone();
    let app = TestApp::start_with("discord-leave-later", |state| state.limiter(shared)).await;
    let world = World::in_app(app, PLAIN).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let key = format!("u:{}", world.bot_uuid);
    leave_budget(&limiter, Class::Write, &key, 0.0);
    let path = format!("/users/@me/guilds/{}", world.guild);
    let left = world.call("DELETE", &path, Value::Null).await;
    assert_eq!(left.status.as_u16(), 429);
    let still = world.call("GET", "/users/@me", Value::Null).await;
    assert_eq!(still.status.as_u16(), 200);
    assert!(!live.until_quiet().await.iter().any(|n| n == "GUILD_DELETE"));
    // Nor does the owner turning it off later count as its own leaving.
    let revoke = format!("/bots/{}/revoke", world.bot_uuid);
    let admin = world.app.admin.token.clone();
    let (status, _) = world.app.call("POST", &revoke, &admin, None).await;
    assert!(status.is_success());
    while let Some(frame) = live.frame().await {
        assert_ne!(frame["t"], "GUILD_DELETE");
    }
}

#[tokio::test]
async fn only_the_leaving_bot_is_told_that_it_left() {
    let world = World::start("leave-alone").await;
    let (other, _) = make_bot(&world.app, "other", PLAIN).await;
    let mut stays = Live::open(listen(&world).await, "").await;
    stays.identify(&other, EVERYTHING).await;
    stays.next("GUILD_CREATE").await;
    let mut goes = [
        Live::start(&world, EVERYTHING).await,
        Live::start(&world, EVERYTHING).await,
    ];
    let path = format!("/users/@me/guilds/{}", world.guild);
    world.ok("DELETE", &path, Value::Null).await;
    for one in &mut goes {
        one.next("GUILD_DELETE").await;
        while one.frame().await.is_some() {}
        assert_eq!(one.closed, Some(4004));
    }
    let names = stays.until_quiet().await;
    assert!(!names.iter().any(|n| n == "GUILD_DELETE"), "{names:?}");
    assert_eq!(stays.closed, None);
}

#[tokio::test]
async fn nothing_of_a_bot_that_left_can_still_be_used() {
    let command = json!({"name": "roll", "description": "x"});
    let mut stage = stage("leave-nothing", command).await;
    let run = stage.run(json!([]), None).await;
    let hook = stage.webhook(&run);
    let answer = json!({"type": 4, "data": {"content": "hi", "components": [button("b")]}});
    assert!(stage.answer(&run, answer).await.status.is_success());
    let Stage { world, .. } = stage;
    let list = format!("/channels/{}/messages?limit=50", world.general_uuid);
    let shown = world.member_reads(&list).await;
    let mut shown = shown.as_array().unwrap().iter();
    let message = shown.find(|one| one["content"] == "hi").unwrap()["id"].clone();
    let path = format!("/users/@me/guilds/{}", world.guild);
    world.ok("DELETE", &path, Value::Null).await;

    for list in ["app-commands", "bot-commands"] {
        let path = format!("/channels/{}/{list}", world.general_uuid);
        assert_eq!(world.member_reads(&path).await, json!([]), "{list}");
    }
    let press = format!(
        "/channels/{}/messages/{}/interactions",
        world.general_uuid,
        message.as_str().unwrap()
    );
    let body = json!({"id": Uuid::now_v7(), "custom_id": "b"});
    let member = world.app.member.token.clone();
    let (status, _) = world.app.call("POST", &press, &member, Some(body)).await;
    assert!(!status.is_success(), "{status}");
    let reply = world.call("POST", &hook, json!({"content": "ghost"})).await;
    assert!(!reply.status.is_success(), "{}", reply.body);
}
