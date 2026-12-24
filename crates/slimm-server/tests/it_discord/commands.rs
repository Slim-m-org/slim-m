// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Registering commands.

use serde_json::{Value, json};

use super::world::{PLAIN, World};
use slimm_server::http;
use slimm_server::permissions::Permissions;

fn dice() -> Value {
    json!({"name": "roll", "description": "Rolls dice", "options": [
        {"type": 4, "name": "sides", "description": "How many", "required": true,
         "min_value": 2, "max_value": 100},
        {"type": 3, "name": "colour", "description": "Which", "autocomplete": true}]})
}

#[tokio::test]
async fn commands_are_made_listed_changed_and_removed_in_both_scopes() {
    let world = World::start("commands").await;
    let everywhere = format!("/applications/{}/commands", world.bot_id);
    let here = format!(
        "/applications/{}/guilds/{}/commands",
        world.bot_id, world.guild
    );
    for base in [&everywhere, &here] {
        let made = world.call("POST", base, dice()).await;
        assert_eq!(made.status, 201);
        let again = world.call("POST", base, dice()).await;
        assert_eq!(
            (again.status.as_u16(), &again.body["id"]),
            (200, &made.body["id"])
        );
        assert_eq!(made.body.get("guild_id").is_some(), base == &here);
        let one = format!("{base}/{}", made.body["id"].as_str().unwrap());
        let changed = world
            .ok("PATCH", &one, json!({"description": "Better dice"}))
            .await;
        assert_eq!(
            (&changed["description"], &changed["options"][0]["name"]),
            (&json!("Better dice"), &json!("sides"))
        );
        assert_ne!(changed["version"], Value::Null);
        assert_eq!(world.get(base).await.as_array().unwrap().len(), 1);
        world.get(&one).await;
        world.ok("DELETE", &one, Value::Null).await;
        world.refused(("GET", &one), Value::Null, 404, 10063).await;
    }
}

#[tokio::test]
async fn a_context_menu_command_has_an_empty_description() {
    let world = World::start("menus").await;
    let base = format!("/applications/{}/commands", world.bot_id);
    let all =
        json!([{"type": 2, "name": "Show avatar"}, {"type": 3, "name": "Quote this"}, dice()]);
    let put = world.ok("PUT", &base, all).await;
    for one in put
        .as_array()
        .unwrap()
        .iter()
        .filter(|one| one["type"] != 1)
    {
        assert_eq!(one["description"], "", "{one}");
    }
    let mut kept = put.clone();
    kept.as_array_mut().unwrap().truncate(1);
    let left = world.ok("PUT", &base, kept).await;
    assert_eq!(
        (left.as_array().unwrap().len(), &left[0]["id"]),
        (1, &put[0]["id"])
    );
}

#[tokio::test]
async fn commands_are_still_there_after_a_restart() {
    let mut world = World::start("restart").await;
    let base = format!("/applications/{}/commands", world.bot_id);
    let before = world.ok("PUT", &base, json!([dice()])).await;
    // A second server over the same database shares nothing in memory with the first.
    world.app.router = http::router(super::support::app::state(world.app.store.clone()));
    assert_eq!(world.get(&base).await, before);
}

#[tokio::test]
async fn a_wrong_command_is_refused_by_field() {
    let world = World::start("bad-command").await;
    let base = format!("/applications/{}/commands", world.bot_id);
    let wrong = json!([dice(), {"name": "Not Ok", "description": "x"}]);
    let said = world.refused(("PUT", &base), wrong, 400, 50035).await;
    assert!(said["errors"]["1"]["name"]["_errors"].is_array(), "{said}");
    let other = format!("/applications/{}/commands", world.guild);
    let reply = world.call("GET", &other, Value::Null).await;
    assert!(reply.status.is_client_error());
}

#[tokio::test]
async fn values_in_another_type_are_read_as_discord_reads_them() {
    let world = World::start("loose-commands").await;
    let app = format!("/applications/{}", world.bot_id);
    let named = |field: &str, value: Value| {
        let mut command = dice();
        command[field] = value;
        command
    };
    for base in [
        format!("{app}/commands"),
        format!("{app}/guilds/{}/commands", world.guild),
    ] {
        let made = world.ok("POST", &base, named("type", json!("1"))).await;
        assert_eq!(made["type"], 1);
        let mut loose = named("type", json!(1.0));
        loose["options"][0]["required"] = json!(1);
        loose["options"][1]["max_length"] = json!("5");
        let put = world.ok("PUT", &base, json!([loose])).await;
        let options = &put[0]["options"];
        assert_eq!(options[0]["required"], true);
        assert_eq!(options[1]["max_length"], 5);
        let one = format!("{base}/{}", put[0]["id"].as_str().unwrap());
        let change = json!({"type": "1", "nsfw": 1});
        assert_eq!(world.ok("PATCH", &one, change).await["nsfw"], true);

        let word = named("type", json!("one"));
        let mut strict = dice();
        strict["options"][0]["type"] = json!("3");
        for (method, path) in [("POST", &base), ("PATCH", &one)] {
            let said = world
                .refused((method, path), word.clone(), 400, 50035)
                .await;
            let code = &said["errors"]["type"]["_errors"][0]["code"];
            assert_eq!(code, "NUMBER_TYPE_COERCE");
            let said = world
                .refused((method, path), strict.clone(), 400, 50035)
                .await;
            let code = &said["errors"]["options"]["0"]["type"]["_errors"][0]["code"];
            assert_eq!(code, "UNION_TYPE_CHOICES");
        }
        let both = json!([word, strict]);
        let said = world.refused(("PUT", &base), both, 400, 50035).await;
        assert!(said["errors"]["0"]["type"]["_errors"].is_array(), "{said}");
        let second = &said["errors"]["1"]["options"]["0"]["type"]["_errors"];
        assert!(second.is_array(), "{said}");
    }
}

#[tokio::test]
async fn other_bodies_take_numbers_as_text_and_1_for_yes() {
    let rights = Permissions::MANAGE_ROLES.union(Permissions::MANAGE_CHANNELS);
    let world = World::with("loose-bodies", PLAIN | rights.bits()).await;
    let roles = format!("/guilds/{}/roles", world.guild);
    let role = json!({"name": "loud", "color": "255", "hoist": 1, "mentionable": 0});
    let made = world.ok("POST", &roles, role).await;
    // The nearest colour of the palette, and not none.
    assert_ne!(made["color"], 0);
    assert_eq!(made["hoist"], true);
    let general = format!("/channels/{}", world.general);
    let edited = world.ok("PATCH", &general, json!({"nsfw": 1})).await;
    assert_eq!(edited["nsfw"], true);
}
