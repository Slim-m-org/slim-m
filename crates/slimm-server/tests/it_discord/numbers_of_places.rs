// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A place or a role keeps its number, whatever id a client gives a new one.

use serde_json::{Value, json};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_server::store::Store;
use uuid::Uuid;

use super::world::{World, number};

/// The smallest id the rule gives the same number as `id`.
fn below(id: &str) -> Uuid {
    let id = Uuid::parse_str(id).unwrap().as_u128();
    let free = (0xFFF << 64) | (((1 << 40) - 1) << 22);
    let twin = Uuid::from_u128(id & !free);
    assert!(twin.as_u128() < id, "an id with nothing random in it");
    twin
}

fn snowflake(text: &str) -> Snowflake {
    Snowflake::parse(text).unwrap()
}

/// What `text` names with nothing remembered, as after a restart.
async fn named(world: &World, kind: Kind, text: &str) -> Option<Uuid> {
    let fresh = Store::new(world.app.pool.clone());
    fresh.discord_object(kind, snowflake(text)).await.unwrap()
}

async fn admin_makes(world: &World, path: &str, body: Value) -> Value {
    let admin = &world.app.admin.token;
    world.native(admin, "POST", path, body).await
}

#[tokio::test]
async fn a_group_does_not_take_a_channels_number() {
    let world = World::start("places-group").await;
    let twin = below(&world.general_uuid);
    let people = [&world.app.admin.id.to_string(), &world.bot_uuid];
    let group = json!({"id": twin, "user_ids": people, "name": "x"});
    let member = &world.app.member.token;
    world.native(member, "POST", "/dms/groups", group).await;
    let general = Uuid::parse_str(&world.general_uuid).unwrap();
    assert_eq!(
        named(&world, Kind::Channel, &world.general).await,
        Some(general)
    );
    world.say(json!({"content": "for the log"})).await;
    let native = |id: &str| format!("/channels/{id}/messages");
    let there = world.member_reads(&native(&world.general_uuid)).await;
    assert_eq!(there[0]["content"], "for the log");
    let group = world.member_reads(&native(&twin.to_string())).await;
    assert_eq!(group, json!([]));
}

/// A thread is found by its first message's number, after every channel was asked.
#[tokio::test]
async fn a_group_does_not_take_a_threads_number() {
    let world = World::start("places-thread").await;
    let member = world.app.member.token.clone();
    let first = world.person_says(&member, "first").await;
    let first = first["id"].as_str().unwrap().to_owned();
    let open = format!("/channels/{}/messages/{first}/thread", world.general_uuid);
    let thread = world.native(&member, "POST", &open, Value::Null).await;
    let thread = thread["id"].as_str().unwrap().to_owned();
    let people = [&world.app.admin.id.to_string(), &world.bot_uuid];
    for id in [below(&first), Uuid::parse_str(&first).unwrap()] {
        let group = json!({"id": id, "user_ids": people});
        world.native(&member, "POST", "/dms/groups", group).await;
        assert_eq!(named(&world, Kind::Channel, &number(&first)).await, None);
    }
    let path = format!("/channels/{}/messages", number(&first));
    world.ok("POST", &path, json!({"content": "reply"})).await;
    let there = format!("/channels/{thread}/messages");
    assert_eq!(world.member_reads(&there).await[0]["content"], "reply");
}

/// One id for a channel and a message still means two numbers.
#[tokio::test]
async fn a_message_with_a_channels_very_id_gets_its_own_number() {
    let world = World::start("places-same").await;
    let path = format!("/channels/{}/messages", world.general_uuid);
    let said = json!({"id": world.general_uuid, "content": "x"});
    let member = &world.app.member.token;
    world.native(member, "POST", &path, said).await;
    let wire = format!("/channels/{}/messages", world.general);
    assert_ne!(world.get(&wire).await[0]["id"], world.general);
}

#[tokio::test]
async fn neither_a_channel_nor_a_category_nor_a_role_takes_a_number() {
    let world = World::start("places-made").await;
    let channel = admin_makes(&world, "/channels", json!({"name": "log"})).await;
    let channel = channel["id"].as_str().unwrap();
    let role = json!({"name": "mods", "permissions": 0});
    let role = admin_makes(&world, "/roles", role).await;
    let role = role["id"].as_str().unwrap();

    let twin = json!({"id": below(channel), "name": "twin"});
    admin_makes(&world, "/channels", twin).await;
    let held = named(&world, Kind::Channel, &number(channel)).await;
    assert_eq!(held.unwrap().to_string(), channel);

    let twin = json!({"id": below(&world.general_uuid), "name": "twin"});
    admin_makes(&world, "/categories", twin).await;
    let held = named(&world, Kind::Channel, &world.general).await;
    assert_eq!(held.unwrap().to_string(), world.general_uuid);

    let twin = json!({"id": below(role), "name": "twin", "permissions": 0});
    admin_makes(&world, "/roles", twin).await;
    let held = named(&world, Kind::Role, &number(role)).await;
    assert_eq!(held.unwrap().to_string(), role);

    let listed = world
        .get(&format!("/guilds/{}/channels", world.guild))
        .await;
    let mut ids: Vec<&str> = listed
        .as_array()
        .unwrap()
        .iter()
        .map(|one| one["id"].as_str().unwrap())
        .collect();
    let all = ids.len();
    ids.sort_unstable();
    ids.dedup();
    assert_eq!(ids.len(), all, "{listed}");
}

async fn forget_everything_settled(world: &World) -> Store {
    sqlx::query("DELETE FROM discord_id_overrides")
        .execute(&world.app.pool)
        .await
        .unwrap();
    Store::new(world.app.pool.clone())
}

/// Rows from before anything had a number: the smaller id is not the older one.
#[tokio::test]
async fn of_old_twins_the_oldest_keeps_the_number() {
    let world = World::start("places-old").await;
    let role = json!({"name": "mods", "permissions": 0});
    let role = admin_makes(&world, "/roles", role).await;
    let role = role["id"].as_str().unwrap().to_owned();
    let people = [&world.app.admin.id.to_string(), &world.bot_uuid];
    let group = below(&world.general_uuid);
    let body = json!({"id": group, "user_ids": people});
    let member = &world.app.member.token;
    world.native(member, "POST", "/dms/groups", body).await;
    let twin = json!({"id": below(&role), "name": "twin", "permissions": 0});
    admin_makes(&world, "/roles", twin).await;

    let updated = forget_everything_settled(&world).await;
    assert_eq!(updated.settle_old_discord_numbers().await.unwrap(), 2);
    let general = Uuid::parse_str(&world.general_uuid).unwrap();
    let held = named(&world, Kind::Channel, &world.general).await;
    assert_eq!(held, Some(general));
    let held = named(&world, Kind::Role, &number(&role)).await;
    assert_eq!(held.unwrap().to_string(), role);
    let groups = updated.discord_number(Kind::Channel, group).await.unwrap();
    assert_ne!(groups.to_string(), world.general);
    // The next start changes nothing.
    assert_eq!(updated.settle_old_discord_numbers().await.unwrap(), 0);
    let again = updated.discord_number(Kind::Channel, group).await.unwrap();
    assert_eq!(again, groups);
}

/// There is no number to be had in a crowded millisecond, so the one after it has to do.
#[tokio::test]
async fn a_twin_from_a_crowded_moment_gets_a_later_number() {
    let world = World::start("places-crowd").await;
    let ms = 1_700_000_000_000_i64;
    let id = |n: u128| Uuid::from_u128(((ms as u128) << 80) | (7 << 76) | (0b10 << 62) | n);
    let (first, twin) = (id(0), id(1 << 30));
    for (at, id) in (0..70).map(id).chain([twin]).enumerate() {
        let sql = "INSERT INTO roles (id, name, permissions, is_everyone, position, created_at)
                   VALUES (?, ?, 0, 0, ?, ?)";
        sqlx::query(sql)
            .bind(id)
            .bind(format!("old {at}"))
            .bind(100 + i64::try_from(at).unwrap())
            .bind(ms)
            .execute(&world.app.pool)
            .await
            .unwrap();
    }
    let store = &world.app.store;
    assert_eq!(store.settle_old_discord_numbers().await.unwrap(), 1);
    let by_rule = Snowflake::from_uuid(first).unwrap();
    let kept = store.discord_number(Kind::Role, first).await.unwrap();
    assert_eq!(kept, by_rule);
    let own = store.discord_number(Kind::Role, twin).await.unwrap();
    assert_eq!(own.unix_ms(), by_rule.unix_ms() + 1);
}

/// A number the server gave out is taken, also by the message whose own id spells it.
#[tokio::test]
async fn a_message_does_not_take_a_number_that_was_given_out() {
    let world = World::start("places-given").await;
    let path = format!("/channels/{}/messages", world.general_uuid);
    let wire = format!("/channels/{}/messages", world.general);
    let member = &world.app.member.token;
    for kind in [Kind::Message, Kind::Channel] {
        let id = Uuid::now_v7();
        let given = number(&id.to_string());
        let row = "INSERT INTO discord_id_overrides (kind, snowflake, id) VALUES (?, ?, ?)";
        let row = sqlx::query(row).bind(kind as i64);
        let row = row.bind(snowflake(&given).0.cast_signed());
        let row = row.bind(Uuid::now_v7());
        row.execute(&world.app.pool).await.unwrap();
        let said = json!({"id": id, "content": "x"});
        world.native(member, "POST", &path, said).await;
        let own = "SELECT COUNT(*) FROM discord_id_overrides WHERE id = ?";
        let own = sqlx::query_scalar::<_, i64>(own).bind(id);
        let own = own.fetch_one(&world.app.pool).await.unwrap();
        assert_eq!(own, 1, "with the message, before anybody reads it");
        assert_ne!(world.get(&wire).await[0]["id"], given.as_str());
    }
}
