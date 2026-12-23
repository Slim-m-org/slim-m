// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who is let into a channel: what a bot writes, and what it may not.

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use super::channel_edit::{KEEPER, at};
use super::world::{PLAIN, World, number};

const VIEW: u64 = 1 << 10;
const SEND: u64 = 1 << 11;

fn row(id: &str, kind: u8, allow: u64, deny: u64) -> Value {
    json!({"id": id, "type": kind, "allow": allow.to_string(), "deny": deny.to_string()})
}

fn held<'a>(channel: &'a Value, id: &str) -> Option<(u64, u64)> {
    let rows = channel["permission_overwrites"].as_array().unwrap();
    let row: &'a Value = rows.iter().find(|row| row["id"] == *id)?;
    let bits = |field: &str| row[field].as_str().unwrap().parse().unwrap();
    Some((bits("allow"), bits("deny")))
}

/// Whether the plain member is listed the channel natively.
async fn member_sees(world: &World, channel: &Value) -> bool {
    let all = world.member_reads("/channels").await;
    let mut all = all.as_array().unwrap().iter();
    all.any(|one| number(one["id"].as_str().unwrap()) == channel["id"])
}

#[tokio::test]
async fn a_ticket_is_closed_to_all_but_those_it_names() {
    let world = World::with("ticket", KEEPER).await;
    let owner = number(&world.app.admin.id.to_string());
    let member = world.member_number();
    // The owner stands above every bot, and still a new channel may be opened to them.
    let rows = json!([
        row(&world.guild, 0, 0, VIEW),
        row(&world.bot_id, 1, VIEW | SEND | 1 << 13 | 1 << 4, 0),
        row(&owner, 1, VIEW | SEND, 0),
    ]);
    let ticket = json!({"name": "ticket", "permission_overwrites": rows});
    let ticket = world.make_channel(ticket).await;
    assert_eq!(held(&ticket, &world.guild).unwrap().1 & VIEW, VIEW);
    assert_eq!(
        held(&ticket, &owner).unwrap().0 & (VIEW | SEND),
        VIEW | SEND
    );
    // What everybody has it may give itself; the rest it holds by its role.
    let own = held(&ticket, &world.bot_id).unwrap().0;
    assert_eq!((own & (VIEW | SEND), own & 1 << 13), (VIEW | SEND, 0));
    assert!(!member_sees(&world, &ticket).await);

    let path = format!("{}/permissions/{member}", at(&ticket));
    let let_in = json!({"type": 1, "allow": (VIEW | SEND).to_string(), "deny": "0"});
    assert_eq!(world.call("PUT", &path, let_in).await.status, 204);
    assert!(member_sees(&world, &ticket).await);
    assert_eq!(world.call("DELETE", &path, Value::Null).await.status, 204);
    assert!(!member_sees(&world, &ticket).await);
    assert_eq!(held(&world.get(&at(&ticket)).await, &member), None);
    world
        .refused(("DELETE", &path), Value::Null, 404, 10009)
        .await;
}

#[tokio::test]
async fn a_whole_list_replaces_the_one_before() {
    let world = World::with("overwrite-list", KEEPER).await;
    let role = number(&world.app.create_role("Helpers", 0).await);
    let made = json!({"name": "x", "permission_overwrites": [
        row(&world.guild, 0, 0, SEND), row(&role, 0, SEND, 0)]});
    let made = world.make_channel(made).await;
    let list = json!({"permission_overwrites": [row(&world.guild, 0, VIEW, SEND | VIEW)]});
    let changed = world.ok("PATCH", &at(&made), list).await;
    assert_eq!(held(&changed, &role), None);
    // Allowed and denied at once is allowed, as there.
    let (allow, deny) = held(&changed, &world.guild).unwrap();
    assert_eq!((allow & VIEW, deny & VIEW, deny & SEND), (VIEW, 0, SEND));
}

#[tokio::test]
async fn an_overwrite_out_of_reach_stands_in_the_way_of_no_other() {
    let world = World::with("overwrite-reach", KEEPER).await;
    let owner = number(&world.app.admin.id.to_string());
    let member = world.member_number();
    let rows = [
        row(&world.guild, 0, 0, VIEW),
        row(&owner, 1, VIEW, 0),
        row(&world.bot_id, 1, VIEW, 0),
    ];
    let made = json!({"name": "x", "permission_overwrites": rows});
    let made = world.make_channel(made).await;
    // A bot sends the whole list back with one more person in it.
    let mut all = made["permission_overwrites"].as_array().unwrap().clone();
    all.push(row(&member, 1, VIEW, 0));
    let changed = json!({"permission_overwrites": all});
    let changed = world.ok("PATCH", &at(&made), changed).await;
    assert!(held(&changed, &member).is_some() && held(&changed, &owner).is_some());
    let path = format!("{}/permissions/{owner}", at(&made));
    let shut = json!({"type": 1, "deny": VIEW.to_string()});
    world.refused(("PUT", &path), shut, 403, 50013).await;
    world
        .refused(("DELETE", &path), Value::Null, 403, 50013)
        .await;
}

#[tokio::test]
async fn a_bot_gives_nobody_what_it_has_not() {
    let world = World::with("overwrite-give", KEEPER).await;
    let ban = 1u64 << 2;
    let asked = json!({"name": "x", "permission_overwrites": [row(&world.guild, 0, ban, 0)]});
    world
        .refused(("POST", &world.channels()), asked, 403, 50013)
        .await;
    let path = format!("/channels/{}/permissions/{}", world.general, world.guild);
    let asked = json!({"type": 0, "allow": ban.to_string()});
    world.refused(("PUT", &path), asked, 403, 50013).await;
    // The administrator's right is nothing an overwrite could carry, there either.
    let asked = json!({"type": 0, "allow": "8"});
    assert_eq!(world.call("PUT", &path, asked).await.status, 204);
    let general = world.get(&format!("/channels/{}", world.general)).await;
    assert_eq!(held(&general, &world.guild), Some((0, 0)));

    // Without the right to manage roles a channel can be made, but not with overwrites.
    let only = PLAIN | Permissions::MANAGE_CHANNELS.bits();
    let world = World::with("overwrite-roles", only).await;
    world.make_channel(json!({"name": "x"})).await;
    let asked = json!({"name": "x", "permission_overwrites": [row(&world.guild, 0, 0, VIEW)]});
    world
        .refused(("POST", &world.channels()), asked, 403, 50013)
        .await;
}

#[tokio::test]
async fn an_unknown_person_or_role_is_named() {
    let world = World::with("overwrite-unknown", KEEPER).await;
    let nobody = "175928847299117063";
    let path = format!("/channels/{}/permissions/{nobody}", world.general);
    let role = json!({"type": 0, "allow": "1024"});
    world.refused(("PUT", &path), role, 404, 10011).await;
    let person = json!({"type": 1, "allow": "1024"});
    world.refused(("PUT", &path), person, 404, 10013).await;
}

#[tokio::test]
async fn a_new_channel_follows_its_category_unless_it_has_its_own() {
    let world = World::with("overwrite-inherit", KEEPER).await;
    let shut = [
        row(&world.guild, 0, 0, VIEW),
        row(&world.bot_id, 1, VIEW, 0),
    ];
    let category = json!({"name": "c", "type": 4, "permission_overwrites": shut});
    let category = world.make_channel(category).await;
    let plain = json!({"name": "in", "parent_id": category["id"], "permission_overwrites": []});
    let plain = world.make_channel(plain).await;
    assert_eq!(
        plain["permission_overwrites"],
        category["permission_overwrites"]
    );
    assert!(!member_sees(&world, &plain).await);
    let own = json!({"name": "own", "parent_id": category["id"],
        "permission_overwrites": [row(&world.guild, 0, 0, SEND)]});
    let own = world.make_channel(own).await;
    assert!(member_sees(&world, &own).await);
}
