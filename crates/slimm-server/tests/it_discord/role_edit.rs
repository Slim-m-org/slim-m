// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Making, dressing, ordering and deleting roles.

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;
use slimm_server::store::RoleChanges;

use super::member_edit::MODERATOR;
use super::world::{PLAIN, World, make_bot};

const SEND_MESSAGES: u64 = 1 << 11;
const MANAGE_GUILD: u64 = 1 << 5;

impl World {
    fn roles(&self) -> String {
        format!("/guilds/{}/roles", self.guild)
    }

    fn one_role(&self, role: &Value) -> String {
        format!("{}/{}", self.roles(), role["id"].as_str().unwrap())
    }

    /// The names from the top down.
    async fn ladder(&self) -> Vec<String> {
        let mut roles = self.get(&self.roles()).await.as_array().unwrap().clone();
        roles.sort_by_key(|role| -role["position"].as_i64().unwrap());
        let name = |role: &Value| role["name"].as_str().unwrap().to_owned();
        roles.iter().map(name).collect()
    }
}

#[tokio::test]
async fn a_role_is_made_changed_and_deleted() {
    let world = World::with("role-edit", MODERATOR).await;
    let body = json!({"name": "Muted", "permissions": SEND_MESSAGES.to_string(),
        "color": 0xFF_0000, "hoist": true, "mentionable": true});
    let made = world.ok("POST", &world.roles(), body).await;
    assert_eq!(made["name"], "Muted");
    assert_eq!(
        (&made["hoist"], &made["mentionable"]),
        (&json!(true), &json!(true))
    );
    assert_eq!(made["color"], 0xFF_0000);
    assert_eq!(made["colors"]["primary_color"], 0xFF_0000);
    let rights = |role: &Value| {
        role["permissions"]
            .as_str()
            .unwrap()
            .parse::<u64>()
            .unwrap()
    };
    assert_eq!(rights(&made) & SEND_MESSAGES, SEND_MESSAGES);

    let path = world.one_role(&made);
    let body = json!({"name": "Quiet", "permissions": "0", "colors": {"primary_color": 0}});
    let quiet = world.ok("PATCH", &path, body).await;
    assert_eq!(
        (&quiet["name"], &quiet["color"], rights(&quiet)),
        (&json!("Quiet"), &json!(0), 0)
    );
    assert_eq!(world.ok("PATCH", &path, json!({})).await, quiet);

    let plain = world.ok("POST", &world.roles(), json!({})).await;
    assert_eq!(plain["name"], "new role");
    let second = world.ok("POST", &world.roles(), json!({})).await;
    assert_eq!(second["name"], "new role (2)");

    world.ok("DELETE", &path, Value::Null).await;
    world.refused(("GET", &path), Value::Null, 404, 10011).await;
    world
        .refused(("DELETE", &path), Value::Null, 404, 10011)
        .await;
}

#[tokio::test]
async fn a_bot_gives_no_right_it_lacks_and_touches_no_role_above() {
    let world = World::with("role-ladder", MODERATOR).await;
    let body = json!({"name": "Boss", "permissions": MANAGE_GUILD.to_string()});
    world
        .refused(("POST", &world.roles()), body, 403, 50013)
        .await;
    let bad = json!({"permissions": "many"});
    world
        .refused(("POST", &world.roles()), bad, 400, 50035)
        .await;

    let own = format!("/guilds/{}/members/{}", world.guild, world.bot_id);
    let held = world.get(&own).await["roles"].clone();
    let all = world.get(&world.roles()).await;
    let mine = all.as_array().unwrap().iter();
    let mine = mine.filter(|role| held.as_array().unwrap().contains(&role["id"]));
    let top = mine.clone().max_by_key(|role| role["position"].as_i64());
    let top = world.one_role(top.unwrap());
    let name = json!({"name": "Mine"});
    world.refused(("PATCH", &top), name, 403, 50013).await;
    for role in mine {
        let reply = world
            .call("DELETE", &world.one_role(role), Value::Null)
            .await;
        let code = reply.body["code"].as_u64().unwrap();
        assert!([50013, 50028].contains(&code), "{}", reply.body);
    }
    let everyone = world.one_role(&json!({"id": world.guild}));
    world
        .refused(("DELETE", &everyone), Value::Null, 400, 50028)
        .await;

    let (plain, _) = make_bot(&world.app, "plain", PLAIN).await;
    let reply = world
        .call_as(&plain, "POST", &world.roles(), json!({}))
        .await;
    assert_eq!(reply.body["code"], 50013);
}

#[tokio::test]
async fn everyones_rights_keep_what_discord_has_no_word_for() {
    let rights = MODERATOR | Permissions::USE_CANVAS.bits() | Permissions::MANAGE_SERVER.bits();
    let world = World::with("everyone-role", rights).await;
    let admin = &world.app.admin.token;
    let native = async || {
        let roles = world.native(admin, "GET", "/roles", Value::Null).await;
        let all = roles.as_array().unwrap().iter();
        let one = all
            .clone()
            .find(|role| role["is_everyone"] == true)
            .unwrap();
        (
            one["id"].as_str().unwrap().to_owned(),
            one["permissions"].as_i64().unwrap(),
        )
    };
    let (id, _) = native().await;
    let canvas = Permissions::USE_CANVAS.bits();
    let start = json!({"permissions": canvas | Permissions::VIEW_CHANNEL.bits()});
    world
        .native(admin, "PATCH", &format!("/roles/{id}"), start)
        .await;
    let everyone = world.one_role(&json!({"id": world.guild}));
    let body = json!({"permissions": SEND_MESSAGES.to_string()});
    world.ok("PATCH", &everyone, body).await;
    let after = native().await.1;
    assert_eq!(after, canvas | Permissions::SEND_MESSAGES.bits());
}

#[tokio::test]
async fn roles_are_put_in_order_below_the_bot() {
    let world = World::with("role-order", MODERATOR).await;
    let mut made = Vec::new();
    for name in ["low", "mid", "high"] {
        let role = world
            .ok("POST", &world.roles(), json!({"name": name}))
            .await;
        made.push(role);
    }
    let spot = |name: &str, ladder: &[String]| ladder.iter().position(|one| one == name).unwrap();
    let before = world.ladder().await;
    let bottom = made.iter().map(|role| role["name"].as_str().unwrap());
    let lowest = bottom
        .max_by_key(|name| spot(name, &before))
        .unwrap()
        .to_owned();
    let find = |name: &str| made.iter().find(|role| role["name"] == name).unwrap()["id"].clone();
    let listed = world.get(&world.roles()).await;
    let listed = listed.as_array().unwrap().iter();
    let ours = listed.filter(|role| made.iter().any(|one| one["id"] == role["id"]));
    let highest = ours.filter_map(|role| role["position"].as_i64()).max();
    let still = before
        .iter()
        .find(|name| **name != lowest && made.iter().any(|role| role["name"] == name.as_str()));
    // One without a place stays where it is.
    let body = json!([
        {"id": find(&lowest), "position": highest.unwrap()},
        {"id": find(still.unwrap())},
    ]);
    world.ok("PATCH", &world.roles(), body).await;
    let after = world.ladder().await;
    for role in made.iter().filter(|role| role["name"] != lowest) {
        let name = role["name"].as_str().unwrap();
        assert!(spot(&lowest, &after) < spot(name, &after), "{after:?}");
    }
    let above = json!([{"id": find(&lowest), "position": 50}]);
    world
        .refused(("PATCH", &world.roles()), above, 403, 50013)
        .await;
}

#[tokio::test]
async fn a_bot_with_no_role_of_its_own_dresses_the_role_it_makes() {
    let world = World::with("role-bots-only", 0).await;
    let roles = world.app.store.list_roles().await.unwrap();
    let bots = roles.iter().find(|role| role.is_bots_role).unwrap().id;
    let changes = RoleChanges {
        permissions: Some(Permissions::MANAGE_ROLES),
        ..RoleChanges::default()
    };
    world.app.store.update_role(bots, changes).await.unwrap();

    let body = json!({"name": "Ticket", "color": 0xFF_0000, "hoist": true});
    let made = world.ok("POST", &world.roles(), body).await;

    assert_eq!(made["hoist"], true);
    assert_ne!(made["color"], 0);
}

#[tokio::test]
async fn a_bot_gets_back_the_very_colour_it_set() {
    let world = World::with("role-colour", MODERATOR).await;
    let made = world
        .ok("POST", &world.roles(), json!({"name": "Hue"}))
        .await;
    assert_eq!(made["color"], 0);
    let path = world.one_role(&made);
    for asked in [0xFF_0000, 0xFE_0000, 0xFF_FFFF, 1] {
        let edited = world.ok("PATCH", &path, json!({ "color": asked })).await;
        assert_eq!(edited["color"], asked);
        assert_eq!(world.get(&path).await["colors"]["primary_color"], asked);
    }
    let newer = json!({"color": 5, "colors": {"primary_color": 0x12_3456}});
    let edited = world.ok("PATCH", &path, newer).await;
    assert_eq!(edited["color"], 0x12_3456);
    for (wrong, code) in [(-1, "NUMBER_TYPE_MIN"), (0x0100_0000, "NUMBER_TYPE_MAX")] {
        let body = json!({ "color": wrong });
        let said = world.refused(("PATCH", &path), body, 400, 50035).await;
        assert_eq!(
            said["errors"]["color"]["_errors"][0]["code"], code,
            "{said}"
        );
    }
    let cleared = world.ok("PATCH", &path, json!({"color": 0})).await;
    assert_eq!(cleared["color"], 0);
}

/// Zero is no colour for a bot, and black is one here.
#[tokio::test]
async fn a_colour_set_in_the_app_is_the_one_bots_see() {
    let world = World::with("role-colour-app", MODERATOR).await;
    let made = world
        .ok("POST", &world.roles(), json!({"name": "Hue"}))
        .await;
    let path = world.one_role(&made);
    let roles = world.app.store.list_roles().await.unwrap();
    let id = roles.iter().find(|role| role.name == "Hue").unwrap().id;
    for (body, seen) in [
        (json!({"color_rgb": 0x00_0080}), 0x00_0080),
        (json!({"color_rgb": 0}), 1),
        (json!({"color": 6}), 0xC7_5B5B),
        (json!({"color": null}), 0),
    ] {
        world
            .owner_does("PATCH", &format!("/roles/{id}"), body)
            .await;
        assert_eq!(world.get(&path).await["color"], seen);
    }
}
