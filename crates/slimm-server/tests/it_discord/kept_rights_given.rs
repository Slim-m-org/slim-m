// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who gives a bot the rights kept beside it, and who gets hold of a bot that has them.

use std::time::Duration;

use serde_json::{Value, json};
use slimm_server::ids::{RoleId, UserId};
use slimm_server::permissions::Permissions;

use super::kept_rights::LARGE;
use super::world::{PLAIN, World, make_bot};

/// Gives an account a role far above the bots.
async fn raise(world: &World, who: UserId, permissions: i64) {
    let role = world
        .app
        .create_role(&format!("Role of {who}"), permissions)
        .await;
    let role = RoleId(role.parse().unwrap());
    sqlx::query("UPDATE roles SET position = 90 WHERE id = ?")
        .bind(role)
        .execute(&world.app.pool)
        .await
        .unwrap();
    world.app.store.assign_role(who, role).await.unwrap();
}

const HELPER: i64 = PLAIN | Permissions::MANAGE_SERVER.bits();

#[tokio::test]
async fn only_a_person_with_manage_server_approves_them() {
    let world = World::with("kept-approve", LARGE).await;
    let path = format!("/bots/{}/permissions", world.bot_uuid);
    let body = json!({"permissions": 0, "discord_rights": ["manage_threads"]});
    for token in [&world.app.member.token, &world.bot] {
        let asked = Some(body.clone());
        let (status, said) = world.app.call("PATCH", &path, token, asked).await;
        assert_eq!(status, 403, "{said}");
    }
    let admin = &world.app.admin.token;
    for odd in [json!(["manage_guild"]), Value::Null] {
        let change = json!({"permissions": 0, "discord_rights": odd});
        let (status, _) = world.app.call("PATCH", &path, admin, Some(change)).await;
        assert_eq!(status, 400);
        let new = json!({"username": "odd", "discord_rights": odd});
        let (status, _) = world.app.call("POST", "/bots", admin, Some(new)).await;
        assert_eq!(status, 400);
    }
}

/// Not even one that manages the server from far above the other bot.
#[tokio::test]
async fn a_bot_approves_nobody() {
    let world = World::start("kept-by-bot").await;
    let (_, other) = make_bot(&world.app, "other", PLAIN).await;
    raise(&world, UserId(world.bot_uuid.parse().unwrap()), LARGE).await;
    let path = format!("/bots/{other}/permissions");
    let change = json!({"permissions": 0, "discord_rights": []});
    let new = json!({"username": "third"});
    for (method, path, body) in [("PATCH", path.as_str(), change), ("POST", "/bots", new)] {
        let asked = Some(body.clone());
        let (status, said) = world.app.call(method, path, &world.bot, asked).await;
        assert_eq!(status, 403, "{method} {said}");
        // A person with the same role may.
        let person = &world.app.member;
        if method == "PATCH" {
            raise(&world, person.id, LARGE).await;
        }
        let done = world
            .app
            .call(method, path, &person.token, Some(body))
            .await;
        assert!(done.0.is_success(), "{method} {}", done.1);
    }
}

/// A person who manages the server and not its channels.
#[tokio::test]
async fn nobody_gives_a_right_that_they_have_no_cover_for() {
    let world = World::start("kept-cover").await;
    raise(&world, world.app.member.id, HELPER).await;
    let token = &world.app.member.token;
    let path = format!("/bots/{}/permissions", world.bot_uuid);
    let set = async |rights: Value| {
        let body = json!({"permissions": PLAIN, "discord_rights": rights});
        world.app.call("PATCH", &path, token, Some(body)).await
    };
    let make = async |name: &str, rights: Value| {
        let body = json!({"username": name, "discord_rights": rights});
        world.app.call("POST", "/bots", token, Some(body)).await
    };
    let (threads, both) = (
        json!(["manage_threads"]),
        json!(["manage_webhooks", "manage_threads"]),
    );
    assert_eq!(set(threads.clone()).await.0, 403);
    assert_eq!(make("one", threads.clone()).await.0, 403);
    assert_eq!(world.shown().await, 0);
    let (status, said) = set(json!(["manage_webhooks"])).await;
    assert_eq!(status, 200, "{said}");
    let (status, made) = make("two", json!(["manage_webhooks"])).await;
    assert_eq!(status, 201, "{made}");
    assert_eq!(
        make("three", json!([])).await.1["bot"]["discord_rights"],
        json!([])
    );

    // What somebody else gave may stay, and may be taken away.
    world.approve(PLAIN, threads).await;
    let (_, now) = set(both.clone()).await;
    assert_eq!(now["discord_rights"], both);
    assert_eq!(set(json!([])).await.1["discord_rights"], json!([]));
    assert_eq!(world.shown().await, 0);
}

/// A bot's token acts with all it has, so it is only for whoever could have given all of it.
#[tokio::test]
async fn a_new_token_takes_the_cover_of_each_right() {
    let world = World::start("kept-token").await;
    raise(&world, world.app.member.id, HELPER).await;
    let token = &world.app.member.token;
    let path = format!("/bots/{}/token", world.bot_uuid);
    world.approve(PLAIN, json!(["manage_threads"])).await;
    let (status, said) = world.app.call("POST", &path, token, None).await;
    assert_eq!(status, 403, "{said}");
    // The refusal left the bot its token.
    assert_eq!(
        world.shown().await,
        slimm_discord::permissions::MANAGE_THREADS
    );
    world.approve(PLAIN, json!(["manage_webhooks"])).await;
    let (status, said) = world.app.call("POST", &path, token, None).await;
    assert_eq!(status, 200, "{said}");
}

/// The change waits for its turn while the right is taken away, and is judged by what is left.
#[tokio::test]
async fn a_right_taken_away_does_not_come_back_with_a_change_made_at_once() {
    let world = World::start("kept-race").await;
    raise(&world, world.app.member.id, HELPER).await;
    let path = format!("/bots/{}/permissions", world.bot_uuid);
    world.approve(PLAIN, json!(["manage_threads"])).await;
    let take_away = async {
        let mut tx = world.app.pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
        tokio::time::sleep(Duration::from_millis(400)).await;
        let gone = sqlx::query("DELETE FROM discord_bot_rights").execute(&mut *tx);
        assert_eq!(gone.await.unwrap().rows_affected(), 1);
        tx.commit().await.unwrap();
    };
    let keep = async {
        tokio::time::sleep(Duration::from_millis(100)).await;
        let body = json!({"permissions": PLAIN, "discord_rights": ["manage_threads"]});
        let helper = &world.app.member.token;
        world.app.call("PATCH", &path, helper, Some(body)).await
    };
    let ((), kept) = tokio::join!(take_away, keep);
    assert_eq!(kept.0, 403, "{}", kept.1);
    assert_eq!(world.shown().await, 0);
}

#[tokio::test]
async fn the_moderation_log_names_them_on_a_new_bot_and_on_a_change() {
    let world = World::start("kept-log").await;
    let new = json!({"username": "ticket", "discord_rights": ["manage_threads"]});
    let admin = &world.app.admin.token;
    world.native(admin, "POST", "/bots", new).await;
    world.approve(PLAIN, json!(["manage_webhooks"])).await;
    world.approve(PLAIN, json!([])).await;
    let said: Vec<String> = sqlx::query_scalar(
        "SELECT reason FROM moderation_audit_log
         WHERE action IN ('bot_create', 'bot_permission_grant')
           AND reason LIKE '%Discord%' ORDER BY id",
    )
    .fetch_all(&world.app.pool)
    .await
    .unwrap();
    let ends = ["Manage Threads", "Manage Webhooks", "none"];
    assert_eq!(said.len(), ends.len(), "{said:?}");
    for (said, end) in said.iter().zip(ends) {
        let wanted = format!("rights for Discord's API: {end}");
        assert!(said.ends_with(&wanted), "{said}");
    }
}
