// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Registering commands.

use serde_json::{Value, json};

use super::world::World;
use slimm_server::http;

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
