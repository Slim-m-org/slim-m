// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot that leaves, and the answers for what slim-m has no counterpart for.

use serde_json::{Value, json};

use super::socket::{EVERYTHING, Live};
use super::support::app::call;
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
