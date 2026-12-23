// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who is let into a channel: what a bot writes, and what it may not.

use serde_json::{Value, json};
use slimm_server::ids::UserId;
use slimm_server::permissions::Permissions;
use uuid::Uuid;

use super::channel_edit::{KEEPER, at};
use super::world::{PLAIN, World, number};
use crate::support::app::register_account;

const VIEW: u64 = 1 << 10;
const SEND: u64 = 1 << 11;
const VIEW_AND_MORE: i64 = PLAIN;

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

/// What bots with a list of roles in their settings send long after one of them is gone.
#[tokio::test]
async fn a_new_channel_is_made_without_the_overwrites_of_nobody() {
    let world = World::with("overwrite-stranger", KEEPER).await;
    let old = world.app.create_role("old", 0).await;
    let old_number = number(&old);
    let roles = format!("/guilds/{}/roles/{old_number}", world.guild);
    world.ok("DELETE", &roles, Value::Null).await;
    let nobody = "999999999999999999";
    for kind in [0, 4] {
        let rows = [
            row(&world.guild, 0, 0, VIEW),
            row(nobody, 0, VIEW, 0),
            row("999999999999999998", 1, VIEW, 0),
            row(&old_number, 0, VIEW, 0),
            row(&world.bot_id, 1, VIEW, 0),
        ];
        let asked = json!({"name": "x", "type": kind, "permission_overwrites": rows});
        let made = world.make_channel(asked).await;
        assert_eq!(made["permission_overwrites"].as_array().unwrap().len(), 2);
        let (_, denied) = held(&made, &world.guild).unwrap();
        let (allowed, _) = held(&made, &world.bot_id).unwrap();
        assert_eq!((denied & VIEW, allowed & VIEW), (VIEW, VIEW));
    }
    let before = world.get(&world.channels()).await;
    // The rest of the row is read as before, and one that is somebody is never left out.
    let mut wrong = row(nobody, 0, 0, 0);
    wrong["allow"] = json!("much");
    let asked = json!({"name": "x", "permission_overwrites": [wrong]});
    world
        .refused(("POST", &world.channels()), asked, 400, 50035)
        .await;
    let as_person = json!({"name": "x", "permission_overwrites": [row(&world.guild, 1, 0, VIEW)]});
    world
        .refused(("POST", &world.channels()), as_person, 404, 10013)
        .await;
    assert_eq!(world.get(&world.channels()).await, before);
    // A change of a channel names it as before.
    let general = format!("/channels/{}", world.general);
    let asked = json!({"permission_overwrites": [row(nobody, 0, VIEW, 0)]});
    world.refused(("PATCH", &general), asked, 404, 10011).await;
}

/// A ticket bot lets in whoever asked, the owner of the server too.
#[tokio::test]
async fn a_bot_lets_somebody_above_it_in_and_takes_nothing_from_them() {
    let world = World::with("overwrite-above", KEEPER).await;
    let owner = number(&world.app.admin.id.to_string());
    let path = format!("/channels/{}/permissions/{owner}", world.general);
    let set = |allow: u64, deny: u64| json!({"type": 1, "allow": allow.to_string(), "deny": deny.to_string()});
    let general = format!("/channels/{}", world.general);
    for allow in [VIEW, VIEW | SEND] {
        world.ok("PUT", &path, set(allow, 0)).await;
        let now = world.get(&general).await;
        let (now, denied) = held(&now, &owner).unwrap();
        assert_eq!((now & (VIEW | SEND), denied), (allow, 0));
    }
    let ban = 1 << 2;
    for (allow, deny) in [(VIEW | SEND, 1 << 13), (0, VIEW), (VIEW, 0), (0, 0)] {
        world
            .refused(("PUT", &path), set(allow, deny), 403, 50013)
            .await;
    }
    let much = world.call("PUT", &path, set(VIEW | SEND | ban, 0)).await;
    assert_eq!(much.body["code"], 50013, "more than the bot holds");
    world
        .refused(("DELETE", &path), Value::Null, 403, 50013)
        .await;
    let (still, denied) = held(&world.get(&general).await, &owner).unwrap();
    assert_eq!((still & (VIEW | SEND), denied), (VIEW | SEND, 0));

    // What a person denied stands until somebody above them lifts it, by either way.
    let admin = &world.app.admin.token;
    let here = format!(
        "/channels/{}/overwrites/member/{}",
        world.general_uuid, world.app.admin.id
    );
    let row = json!({"allow": Permissions::VIEW_CHANNEL.bits(), "deny": Permissions::SEND_MESSAGES.bits()});
    world.native(admin, "PUT", &here, row).await;
    for (method, body) in [
        ("PUT", set(VIEW, 0)),
        ("PUT", set(VIEW | SEND, 0)),
        ("DELETE", Value::Null),
    ] {
        world.refused((method, &path), body, 403, 50013).await;
    }
    let (still, denied) = held(&world.get(&general).await, &owner).unwrap();
    assert_eq!((still & (VIEW | SEND), denied & SEND), (VIEW, SEND));

    // Over the app's own API the rank counts as before.
    let native = format!("/channels/{}/overwrites", world.general_uuid);
    let row =
        json!({"kind": "member", "id": world.app.admin.id.to_string(), "allow": VIEW_AND_MORE});
    let body = Some(json!({"overwrites": [row]}));
    let (status, said) = world.app.call("PUT", &native, &world.bot, body).await;
    assert_eq!(status, 403, "{said}");
    assert_eq!(said["code"], "role_hierarchy");
}

#[tokio::test]
async fn a_role_above_the_bot_is_not_let_in_by_it() {
    let world = World::with("overwrite-role-above", KEEPER).await;
    let roles = world.native(&world.app.admin.token, "GET", "/roles", Value::Null);
    let roles = roles.await;
    let top = roles.as_array().unwrap().iter();
    let top = top.max_by_key(|role| role["position"].as_i64()).unwrap();
    let path = format!(
        "/channels/{}/permissions/{}",
        world.general,
        number(top["id"].as_str().unwrap())
    );
    let asked = json!({"type": 0, "allow": VIEW.to_string()});
    world.refused(("PUT", &path), asked, 403, 50013).await;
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

/// Somebody else's write is stored while the bot's waits for its turn: what is there then counts.
#[tokio::test]
async fn an_overwrite_is_judged_by_what_is_there_when_it_is_stored() {
    let world = World::with("overwrite-turn", KEEPER).await;
    let role = world.app.create_role("High", PLAIN).await;
    let raise = "UPDATE roles SET position = 50 WHERE id = ?";
    let role = Uuid::parse_str(&role).unwrap();
    let raised = sqlx::query(raise).bind(role).execute(&world.app.pool);
    raised.await.unwrap();
    let id = async |name: &str| register_account(&world.app.store, name).await.id;
    let (high, low) = (id("highup").await, id("lowdown").await);
    let give = "INSERT INTO member_roles (user_id, role_id) VALUES (?, ?)";
    let given = sqlx::query(give).bind(high).bind(role);
    given.execute(&world.app.pool).await.unwrap();

    let channel = world.app.create_channel("turns").await;
    let native = Uuid::parse_str(&channel).unwrap();
    let path = |who: UserId| {
        let who = number(&who.to_string());
        format!("/channels/{}/permissions/{who}", number(&channel))
    };
    // It may let in somebody above it, but not lift what keeps them out.
    let asks = [
        (high, json!({"type": 1, "allow": "1024", "deny": "0"})),
        (low, json!({"type": 1, "allow": "0", "deny": "2048"})),
    ];
    for (who, body) in asks {
        let path = path(who);
        let meanwhile = async {
            let mut tx = world.app.pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
            tokio::time::sleep(std::time::Duration::from_millis(400)).await;
            let other = match who == high {
                true => sqlx::query(
                    "INSERT INTO channel_overwrites (channel_id, target_type, target_id, allow, deny)
                     VALUES (?, 'member', ?, 0, 4)",
                )
                .bind(native)
                .bind(who),
                false => sqlx::query(give).bind(who).bind(role),
            };
            other.execute(&mut *tx).await.unwrap();
            tx.commit().await.unwrap();
        };
        let asked = async {
            tokio::time::sleep(std::time::Duration::from_millis(100)).await;
            world.refused(("PUT", &path), body, 403, 50013).await
        };
        tokio::join!(meanwhile, asked);
    }
    let rows = "SELECT target_id, allow, deny FROM channel_overwrites WHERE channel_id = ?";
    let rows: Vec<(UserId, i64, i64)> = sqlx::query_as(rows)
        .bind(native)
        .fetch_all(&world.app.pool)
        .await
        .unwrap();
    assert_eq!(rows, [(high, 0, 4)]);
}
