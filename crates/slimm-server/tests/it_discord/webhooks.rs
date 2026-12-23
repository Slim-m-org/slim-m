// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Making, listing and deleting webhooks, and who is shown the token of one.

use serde_json::{Value, json};
use slimm_discord::gateway::intent;
use slimm_server::ids::{ChannelId, RoleId, UserId};
use slimm_server::permissions::Permissions;

use super::hidden::hide;
use super::socket::{EVERYTHING, Live};
use super::world::{PLAIN, World, make_bot, number};

pub const MANAGES: i64 = PLAIN | Permissions::MANAGE_SERVER.bits();

pub async fn make(world: &World, name: &str) -> Value {
    let path = format!("/channels/{}/webhooks", world.general);
    world.ok("POST", &path, json!({"name": name})).await
}

/// The address of a webhook with its token, as a library builds it.
pub fn address(webhook: &Value) -> String {
    let text = |key: &str| webhook[key].as_str().unwrap();
    format!("/webhooks/{}/{}", text("id"), text("token"))
}

/// A webhook an administrator made in the app; its number and its token.
pub async fn native_webhook(world: &World) -> (String, String) {
    let body = json!({"channel_id": world.general_uuid, "label": "Grafana"});
    let made = world
        .native(&world.app.admin.token, "POST", "/webhooks", body)
        .await;
    let path = made["delivery_path"].as_str().unwrap();
    let token = path.rsplit_once('/').unwrap().1.to_owned();
    (number(made["webhook"]["id"].as_str().unwrap()), token)
}

#[tokio::test]
async fn a_bot_makes_a_webhook_and_finds_it_again_with_its_token() {
    let world = World::with("hooks", MANAGES).await;
    let made = make(&world, "Log").await;
    assert_eq!(made["name"], "Log");
    assert_eq!(made["channel_id"], world.general.as_str());
    assert_eq!(made["guild_id"], world.guild.as_str());
    assert_eq!(made["application_id"], world.bot_id.as_str());
    assert_eq!(made["user"]["id"], world.bot_id.as_str());
    let id = made["id"].as_str().unwrap();

    for path in [
        format!("/channels/{}/webhooks", world.general),
        format!("/guilds/{}/webhooks", world.guild),
    ] {
        assert_eq!(world.get(&path).await, json!([made]), "{path}");
    }
    assert_eq!(world.get(&format!("/webhooks/{id}")).await, made);

    let renamed = json!({"name": "Audit", "avatar": null});
    let renamed = world.ok("PATCH", &format!("/webhooks/{id}"), renamed).await;
    assert_eq!(
        (&renamed["name"], &renamed["token"]),
        (&json!("Audit"), &made["token"])
    );

    let path = format!("/webhooks/{id}");
    world.ok("DELETE", &path, Value::Null).await;
    world.refused(("GET", &path), Value::Null, 404, 10015).await;
    let gone = world.bare("GET", &address(&made), Value::Null).await;
    assert_eq!(
        (gone.status.as_u16(), &gone.body["code"]),
        (404, &json!(10015))
    );
}

#[tokio::test]
async fn the_token_alone_reads_renames_and_deletes_the_bots_webhook() {
    let world = World::with("hooks-own", MANAGES).await;
    let made = make(&world, "Log").await;
    let path = address(&made);
    let seen = world.bare("GET", &path, Value::Null).await;
    assert_eq!(seen.body["id"], made["id"]);
    assert_eq!(
        seen.body["user"],
        Value::Null,
        "Discord leaves the maker out"
    );
    let renamed = world.bare("PATCH", &path, json!({"name": "New"})).await;
    assert_eq!(renamed.body["name"], "New");
    assert_eq!(world.bare("DELETE", &path, Value::Null).await.status, 204);
    assert_eq!(world.bare("GET", &path, Value::Null).await.status, 404);
}

#[tokio::test]
async fn a_token_is_shown_to_the_bot_it_was_made_for_only() {
    let world = World::with("hooks-secret", MANAGES).await;
    let made = make(&world, "Log").await;
    let (by_person, _) = native_webhook(&world).await;
    let (other, _) = make_bot(&world.app, "other", MANAGES).await;
    let path = format!("/guilds/{}/webhooks", world.guild);

    let seen = world.call_as(&other, "GET", &path, Value::Null).await;
    assert_eq!(seen.body.as_array().unwrap().len(), 2);
    let token = made["token"].as_str().unwrap();
    assert!(!seen.body.to_string().contains(token), "{}", seen.body);
    assert!(
        seen.body
            .as_array()
            .unwrap()
            .iter()
            .all(|one| one.get("token").is_none())
    );

    let own = world.get(&path).await;
    let of_person = own
        .as_array()
        .unwrap()
        .iter()
        .find(|one| one["id"] == by_person.as_str());
    assert!(of_person.unwrap().get("token").is_none(), "{own}");
    let native = world
        .native(&world.app.admin.token, "GET", "/webhooks", Value::Null)
        .await;
    assert!(!native.to_string().contains(token), "{native}");
}

#[tokio::test]
async fn an_address_that_was_replaced_is_not_shown_again() {
    let world = World::with("hooks-rotated", MANAGES).await;
    // The second is the bot itself, through the app's own API: that address is random as well.
    for who in [&world.app.admin.token, &world.bot] {
        let made = make(&world, "Log").await;
        let all = world.native(who, "GET", "/webhooks", Value::Null).await;
        let path = format!("/webhooks/{}/rotate", all[0]["id"].as_str().unwrap());
        world.native(who, "POST", &path, Value::Null).await;

        let old = world.bare("GET", &address(&made), Value::Null).await;
        assert_eq!(old.status, 404);
        let path = format!("/webhooks/{}", made["id"].as_str().unwrap());
        assert_eq!(world.get(&path).await.get("token"), None);
        world.ok("DELETE", &path, Value::Null).await;
    }
}

/// Natively an administrator is still listed what is left of one.
#[tokio::test]
async fn the_webhook_of_a_deleted_channel_is_as_good_as_none() {
    let world = World::with("hooks-no-channel", MANAGES).await;
    // Straight into the tables, as the app asks for a password to make an administrator.
    let role = world.app.create_role("Boss", 0).await;
    sqlx::query("UPDATE roles SET permissions = ? WHERE id = ?")
        .bind(Permissions::ADMINISTRATOR.bits())
        .bind(role.parse::<uuid::Uuid>().unwrap())
        .execute(&world.app.pool)
        .await
        .unwrap();
    let (bot, role) = (world.bot_uuid.parse().unwrap(), role.parse().unwrap());
    let store = &world.app.store;
    store.assign_role(UserId(bot), RoleId(role)).await.unwrap();

    let gone = world.app.create_channel("gone").await;
    let admin = &world.app.admin.token;
    let body = json!({"channel_id": gone, "label": "left over"});
    world.native(admin, "POST", "/webhooks", body).await;
    let id = ChannelId(gone.parse().unwrap());
    world.app.store.delete_channel(id).await.unwrap();
    let listed = world
        .native(&world.bot, "GET", "/webhooks", Value::Null)
        .await;
    assert_eq!(listed.as_array().unwrap().len(), 1);
    let shelf = format!("/guilds/{}/webhooks", world.guild);
    assert_eq!(world.get(&shelf).await, json!([]));
}

#[tokio::test]
async fn a_webhook_dies_with_the_bot_that_made_it() {
    let world = World::with("hooks-orphan", MANAGES).await;
    let made = make(&world, "Log").await;
    let path = format!("/members/{}/removal", world.bot_uuid);
    let admin = &world.app.admin.token;
    world.native(admin, "PUT", &path, json!({})).await;
    let reply = world
        .bare("POST", &address(&made), json!({"content": "x"}))
        .await;
    assert_eq!(
        (reply.status.as_u16(), &reply.body["code"]),
        (404, &json!(10015))
    );
}

#[tokio::test]
async fn without_the_right_there_are_no_webhooks() {
    let world = World::start("hooks-refused").await;
    let (id, _) = native_webhook(&world).await;
    let (channel, guild) = (&world.general, &world.guild);
    for (method, path, body) in [
        ("GET", format!("/channels/{channel}/webhooks"), Value::Null),
        (
            "POST",
            format!("/channels/{channel}/webhooks"),
            json!({"name": "x"}),
        ),
        ("GET", format!("/guilds/{guild}/webhooks"), Value::Null),
        ("GET", format!("/webhooks/{id}"), Value::Null),
        ("PATCH", format!("/webhooks/{id}"), json!({"name": "x"})),
        ("DELETE", format!("/webhooks/{id}"), Value::Null),
    ] {
        world.refused((method, &path), body, 403, 50013).await;
    }
}

#[tokio::test]
async fn a_webhook_of_a_hidden_channel_is_as_good_as_none() {
    // Managing the server shows nobody a channel that is closed to them.
    let world = World::with("hooks-hidden", Permissions::MANAGE_SERVER.bits()).await;
    let made = make(&world, "Log").await;
    let staff = world.app.create_channel("staff").await;
    let body = json!({"channel_id": staff, "label": "secret"});
    let admin = &world.app.admin.token;
    let secret = world.native(admin, "POST", "/webhooks", body).await;
    hide(&world, &staff).await;
    let secret = number(secret["webhook"]["id"].as_str().unwrap());

    let all = world
        .get(&format!("/guilds/{}/webhooks", world.guild))
        .await;
    assert_eq!(all, json!([made]));
    let path = format!("/webhooks/{secret}");
    for (method, body) in [
        ("GET", Value::Null),
        ("PATCH", json!({"name": "x"})),
        ("DELETE", Value::Null),
    ] {
        world.refused((method, &path), body, 404, 10015).await;
    }
    let path = format!("/channels/{}/webhooks", number(&staff));
    world.refused(("GET", &path), Value::Null, 403, 50001).await;
    world
        .refused(("POST", &path), json!({"name": "x"}), 403, 50001)
        .await;
}

#[tokio::test]
async fn a_wrong_number_and_a_wrong_token_get_one_answer() {
    let world = World::with("hooks-guess", MANAGES).await;
    let made = make(&world, "Log").await;
    let id = made["id"].as_str().unwrap();
    let mut said = Vec::new();
    for path in [
        format!("/webhooks/{id}/wrong"),
        "/webhooks/175928847299117063/wrong".to_owned(),
        format!(
            "/webhooks/175928847299117063/{}",
            made["token"].as_str().unwrap()
        ),
    ] {
        let reply = world.bare("POST", &path, json!({"content": "x"})).await;
        said.push((reply.status, reply.body));
    }
    assert_eq!(said[0].0, 404);
    assert!(said.iter().all(|one| *one == said[0]), "{said:?}");
}

#[tokio::test]
async fn what_a_webhook_cannot_be_here_is_said() {
    let world = World::with("hooks-limits", MANAGES).await;
    let made = make(&world, "Log").await;
    let other = number(&world.app.create_channel("other").await);
    let path = format!("/webhooks/{}", made["id"].as_str().unwrap());
    let said = world
        .refused(("PATCH", &path), json!({"channel_id": other}), 400, 50035)
        .await;
    assert!(said["errors"]["channel_id"].is_object(), "{said}");
    let path = format!("/channels/{other}/webhooks");
    world.refused(("POST", &path), json!({}), 400, 50035).await;
    let long = json!({"name": "x".repeat(81)});
    world.refused(("POST", &path), long, 400, 50035).await;
}

#[tokio::test]
async fn whoever_manages_webhooks_hears_of_each_change() {
    let world = World::with("hooks-live", MANAGES).await;
    let all = EVERYTHING | intent::GUILD_WEBHOOKS;
    let mut live = Live::start(&world, all).await;
    let (blind, _) = make_bot(&world.app, "blind", PLAIN).await;
    let mut other = Live::open(super::socket::listen(&world).await, "").await;
    other.identify(&blind, all).await;
    other.next("GUILD_CREATE").await;

    let made = make(&world, "Log").await;
    let place = json!({"guild_id": world.guild, "channel_id": world.general});
    assert_eq!(live.next("WEBHOOKS_UPDATE").await, place);
    world
        .bare("PATCH", &address(&made), json!({"name": "New"}))
        .await;
    assert_eq!(live.next("WEBHOOKS_UPDATE").await, place);
    world.bare("DELETE", &address(&made), Value::Null).await;
    assert_eq!(live.next("WEBHOOKS_UPDATE").await, place);
    let heard = other.until_quiet().await;
    assert!(!heard.contains(&"WEBHOOKS_UPDATE".to_owned()), "{heard:?}");
}

#[tokio::test]
async fn the_webhook_of_a_bot_that_left_stays_and_others_can_remove_it() {
    let world = World::with("hooks-left", MANAGES).await;
    let (first, second) = (make(&world, "One").await, make(&world, "Two").await);
    let leave = format!("/users/@me/guilds/{}", world.guild);
    world.ok("DELETE", &leave, Value::Null).await;
    let first_address = address(&first);
    let post = world.bare("POST", &first_address, json!({"content": "x"}));
    assert_eq!(post.await.body["code"], json!(10015), "it posts no more");

    let admin = &world.app.admin.token;
    let listed = world.native(admin, "GET", "/webhooks", Value::Null).await;
    let listed = listed.as_array().unwrap();
    assert_eq!(listed.len(), 2);
    let two = listed.iter().find(|one| one["label"] == "Two").unwrap();
    let off = format!("/webhooks/{}/revoke", two["id"].as_str().unwrap());
    world.native(admin, "POST", &off, Value::Null).await;

    let (other, _) = make_bot(&world.app, "keeper", MANAGES).await;
    let shelf = format!("/guilds/{}/webhooks", world.guild);
    let seen = world.call_as(&other, "GET", &shelf, Value::Null).await.body;
    assert_eq!(seen.as_array().unwrap().len(), 1);
    assert_eq!((&seen[0]["id"], seen[0].get("token")), (&first["id"], None));
    let one = format!("/webhooks/{}", first["id"].as_str().unwrap());
    let gone = world.call_as(&other, "DELETE", &one, Value::Null).await;
    assert_eq!(gone.status.as_u16(), 204);
    let left = world.call_as(&other, "GET", &shelf, Value::Null).await.body;
    assert_eq!((&left, second["name"].as_str()), (&json!([]), Some("Two")));
}
