// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Kicks, bans and what a bot is told of them.

use serde_json::{Value, json};
use uuid::Uuid;

use super::member_edit::MODERATOR;
use super::socket::{EVERYTHING, Live};
use super::support::app::register_id;
use super::world::{PLAIN, World, make_bot, number};
use slimm_server::permissions::Permissions;

const GUILD_MODERATION: u64 = 1 << 2;

impl World {
    fn bans(&self) -> String {
        format!("/guilds/{}/bans", self.guild)
    }
}

#[tokio::test]
async fn a_ban_is_listed_with_its_reason_and_lifted() {
    let world = World::with("ban", MODERATOR).await;
    let who = world.member_number();
    let one = format!("{}/{who}", world.bans());
    world.refused(("GET", &one), Value::Null, 404, 10026).await;
    world
        .refused(("DELETE", &one), Value::Null, 404, 10026)
        .await;
    let body = json!({"delete_message_seconds": 0});
    let done = world.call_because(("PUT", &one), body, "Spam%20bot").await;
    assert_eq!(done.status.as_u16(), 204);

    let ban = world.get(&one).await;
    assert_eq!(
        (&ban["user"]["id"], &ban["reason"]),
        (&json!(who), &json!("Spam bot"))
    );
    assert_eq!(world.get(&world.bans()).await, json!([ban]));
    let past = format!("{}?after={who}", world.bans());
    assert_eq!(world.get(&past).await, json!([]));
    world
        .refused(("GET", &world.member_path()), Value::Null, 404, 10007)
        .await;

    world.ok("DELETE", &one, Value::Null).await;
    assert_eq!(world.get(&world.bans()).await, json!([]));
    let unknown = format!("{}/123", world.bans());
    world
        .refused(("PUT", &unknown), json!({}), 404, 10013)
        .await;
}

#[tokio::test]
async fn a_ban_takes_messages_along_when_it_says_so() {
    let world = World::with("ban-sweep", MODERATOR).await;
    world.person_says(&world.app.member.token, "buy this").await;
    let one = format!("{}/{}", world.bans(), world.member_number());
    world
        .ok("PUT", &one, json!({"delete_message_days": 1}))
        .await;
    let messages = format!("/channels/{}/messages", world.general);
    assert_eq!(world.get(&messages).await, json!([]));
}

#[tokio::test]
async fn a_kick_is_no_ban() {
    let world = World::with("bot-kick", MODERATOR).await;
    let path = world.member_path();
    world.ok("DELETE", &path, Value::Null).await;
    world
        .refused(("DELETE", &path), Value::Null, 404, 10007)
        .await;
    assert_eq!(world.get(&world.bans()).await, json!([]));
    let one = format!("{}/{}", world.bans(), world.member_number());
    world.refused(("GET", &one), Value::Null, 404, 10026).await;
}

#[tokio::test]
async fn nobody_puts_out_the_owner_itself_or_without_the_right() {
    let world = World::with("ban-ladder", MODERATOR).await;
    let owner = number(&world.app.admin.id.to_string());
    let (plain, _) = make_bot(&world.app, "plain", PLAIN).await;
    for who in [&owner, &world.bot_id] {
        let ban = format!("{}/{who}", world.bans());
        world.refused(("PUT", &ban), json!({}), 403, 50013).await;
        let kick = format!("/guilds/{}/members/{who}", world.guild);
        world
            .refused(("DELETE", &kick), Value::Null, 403, 50013)
            .await;
    }
    let ban = format!("{}/{}", world.bans(), world.member_number());
    for (method, path) in [
        ("PUT", ban),
        ("DELETE", world.member_path()),
        ("GET", world.bans()),
    ] {
        let reply = world.call_as(&plain, method, &path, Value::Null).await;
        assert_eq!(reply.body["code"], 50013, "{method} {path}");
    }
}

#[tokio::test]
async fn many_are_banned_at_once_and_the_rest_are_named() {
    let world = World::with("bulk-ban", MODERATOR).await;
    let other = register_id(&world.app.store, "other").await.to_string();
    let owner = number(&world.app.admin.id.to_string());
    let path = format!("/guilds/{}/bulk-ban", world.guild);
    let body = json!({"user_ids": [world.member_number(), owner, "123", number(&other)]});
    let done = world.ok("POST", &path, body).await;
    assert_eq!(
        done["banned_users"],
        json!([world.member_number(), number(&other)])
    );
    assert_eq!(done["failed_users"], json!(["123", owner]));
    let nobody = json!({"user_ids": [owner]});
    world.refused(("POST", &path), nobody, 400, 500_000).await;
}

#[tokio::test]
async fn the_idle_without_a_role_are_pruned() {
    let rights = MODERATOR | Permissions::MANAGE_SERVER.bits();
    let world = World::with("prune", rights).await;
    let store = &world.app.store;
    let role = world.app.create_role("Regular", 0).await;
    for (name, held) in [("gone", false), ("regular", true)] {
        let id = register_id(store, name).await;
        store.stamp_last_online(id, 1).await.unwrap();
        if held {
            let role = slimm_server::ids::RoleId(Uuid::parse_str(&role).unwrap());
            store.assign_role(id, role).await.unwrap();
        }
    }
    let path = format!("/guilds/{}/prune", world.guild);
    assert_eq!(world.get(&format!("{path}?days=7")).await["pruned"], 1);
    let both = format!("{path}?days=7&include_roles={}", number(&role));
    assert_eq!(world.get(&both).await["pruned"], 2);
    let body = json!({"days": 7, "compute_prune_count": "true"});
    assert_eq!(world.ok("POST", &path, body).await["pruned"], 1);
    assert_eq!(world.get(&format!("{path}?days=7")).await["pruned"], 0);
    world
        .refused(("GET", &format!("{path}?days=31")), Value::Null, 400, 50035)
        .await;
}

#[tokio::test]
async fn a_bot_that_may_ban_is_told_of_bans() {
    let world = World::with("ban-events", MODERATOR).await;
    let mut live = Live::start(&world, EVERYTHING | GUILD_MODERATION).await;
    let one = format!("{}/{}", world.bans(), world.member_number());
    world.ok("PUT", &one, json!({})).await;
    let told = live.next("GUILD_BAN_ADD").await;
    assert_eq!(
        (&told["user"]["id"], &told["guild_id"]),
        (&json!(world.member_number()), &json!(world.guild))
    );
    live.next("GUILD_MEMBER_REMOVE").await;
    world.ok("DELETE", &one, Value::Null).await;
    live.next("GUILD_BAN_REMOVE").await;
    live.next("GUILD_MEMBER_ADD").await;
    world.ok("DELETE", &world.member_path(), Value::Null).await;
    let names = live.until_quiet().await;
    assert!(
        names.contains(&"GUILD_MEMBER_REMOVE".to_owned()),
        "{names:?}"
    );
    assert!(!names.contains(&"GUILD_BAN_ADD".to_owned()), "{names:?}");
}

#[tokio::test]
async fn a_bot_that_may_not_ban_only_sees_people_leave() {
    let world = World::start("ban-unseen").await;
    let mut live = Live::start(&world, EVERYTHING | GUILD_MODERATION).await;
    let path = format!("/members/{}/removal", world.app.member.id);
    world
        .native(&world.app.admin.token, "PUT", &path, json!({}))
        .await;
    let names = live.until_quiet().await;
    assert!(
        names.contains(&"GUILD_MEMBER_REMOVE".to_owned()),
        "{names:?}"
    );
    assert!(!names.contains(&"GUILD_BAN_ADD".to_owned()), "{names:?}");
}
