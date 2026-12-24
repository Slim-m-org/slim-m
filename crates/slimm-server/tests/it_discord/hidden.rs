// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a bot may not see, it does not see through this API either.

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use super::interactions::button;
use super::socket::{EVERYTHING, Live};
use super::world::{World, number};

/// A channel only the owner sees.
pub async fn closed_channel(world: &World) -> String {
    let id = world.app.create_channel("staff").await;
    hide(world, &id).await;
    id
}

/// Leaves the channel to the owner.
pub async fn hide(world: &World, id: &str) {
    deny(world, id, Permissions::VIEW_CHANNEL).await;
}

/// Takes a right in the channel from everyone without a role that grants it.
pub async fn deny(world: &World, id: &str, right: Permissions) {
    let roles = world
        .native(&world.app.admin.token, "GET", "/roles", Value::Null)
        .await;
    let everyone = roles
        .as_array()
        .unwrap()
        .iter()
        .find(|role| role["is_everyone"] == true);
    let everyone = everyone.unwrap()["id"].as_str().unwrap();
    let path = format!("/channels/{id}/overwrites/role/{everyone}");
    let body = json!({"allow": 0, "deny": right.bits()});
    world
        .native(&world.app.admin.token, "PUT", &path, body)
        .await;
}

#[tokio::test]
async fn a_hidden_channel_reads_like_one_that_never_was() {
    // Without a role that grants the view everywhere, the server's own denial decides.
    let world = World::with("hidden", 0).await;
    let hidden = number(&closed_channel(&world).await);
    let listed = world
        .get(&format!("/guilds/{}/channels", world.guild))
        .await;
    assert!(!listed.to_string().contains(&hidden), "{listed}");
    for channel in [hidden.as_str(), "175928847299117063"] {
        for path in ["", "/messages", "/pins", "/messages/175928847299117063"] {
            let path = format!("/channels/{channel}{path}");
            world.refused(("GET", &path), Value::Null, 403, 50001).await;
        }
        let path = format!("/channels/{channel}/messages");
        world
            .refused(("POST", &path), json!({"content": "x"}), 403, 50001)
            .await;
    }
}

#[tokio::test]
async fn nothing_from_a_hidden_channel_arrives_live() {
    let world = World::with("hidden-live", 0).await;
    let hidden = closed_channel(&world).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let path = format!("/channels/{hidden}/messages");
    let body = json!({"id": uuid::Uuid::now_v7(), "content": "secret"});
    world
        .native(&world.app.admin.token, "POST", &path, body)
        .await;
    assert_eq!(live.until_quiet().await, [] as [String; 0]);
    world.person_says(&world.app.member.token, "open").await;
    assert_eq!(live.next("MESSAGE_CREATE").await["content"], "open");
}

#[tokio::test]
async fn a_bot_without_the_right_is_told_so() {
    let world = World::with("rights", 0).await;
    let said = world.person_says(&world.app.member.token, "mine").await;
    let id = number(said["id"].as_str().unwrap());
    let path = format!("/channels/{}/messages/{id}", world.general);
    world
        .refused(("DELETE", &path), Value::Null, 403, 50013)
        .await;
    let pin = format!("/channels/{}/pins/{id}", world.general);
    world.refused(("PUT", &pin), Value::Null, 403, 50013).await;
}

#[tokio::test]
async fn another_bots_interaction_is_nobodys_business() {
    let mut stage =
        super::interactions::stage("other-bot", json!({"name": "x", "description": "x"})).await;
    let shown = stage
        .world
        .say(json!({"content": "g", "components": [button("go")]}))
        .await;
    let (_, second) = super::world::make_bot(&stage.world.app, "second", super::world::PLAIN).await;
    let press = stage.press(&shown, "go", Value::Null).await;
    let path = format!(
        "/webhooks/{}/{}",
        number(&second),
        press["token"].as_str().unwrap()
    );
    let reply = stage
        .world
        .call("POST", &path, json!({"content": "x"}))
        .await;
    assert!(reply.status.is_client_error(), "{}", reply.body);
}

/// A person may see more than the bot whose command they use.
#[tokio::test]
async fn a_command_that_names_a_hidden_channel_tells_the_bot_nothing_of_it() {
    let world = World::with("hidden-option", 0).await;
    let hidden = closed_channel(&world).await;
    let options = json!([{"type": 7, "name": "where", "description": "x"}]);
    let command = json!({"name": "look", "description": "x", "options": options});
    let mut stage = super::interactions::stage_in(world, command).await;
    let admin = stage.world.app.admin.token.clone();
    let offers = format!("/channels/{}/app-commands", stage.world.general_uuid);
    let offers = stage
        .world
        .native(&admin, "GET", &offers, Value::Null)
        .await;
    let run = format!(
        "/channels/{}/app-commands/{}/run",
        stage.world.general_uuid,
        offers[0]["id"].as_str().unwrap()
    );
    let options = json!([{"name": "where", "type": 7, "value": hidden}]);
    let body = json!({"id": uuid::Uuid::now_v7(), "options": options});
    stage.world.native(&admin, "POST", &run, body).await;
    let sent = stage.interaction().await;
    assert!(!sent.to_string().contains("staff"), "{sent}");
    assert!(sent["data"]["resolved"]["channels"].is_null(), "{sent}");

    let there = format!("/channels/{hidden}/app-commands");
    let there = stage.world.native(&admin, "GET", &there, Value::Null).await;
    assert_eq!(there, json!([]), "its commands are not on offer there");
}

#[tokio::test]
async fn what_a_bot_writes_does_not_reach_into_a_hidden_channel() {
    let world = World::with("hidden-compose", 0).await;
    let hidden = closed_channel(&world).await;
    let admin = &world.app.admin.token;
    let path = format!("/channels/{hidden}/messages");
    let body = json!({"id": uuid::Uuid::now_v7(), "content": "salaries"});
    let secret = world.native(admin, "POST", &path, body).await;

    let text = format!("see <#{}>", number(&hidden));
    let picker = json!({"type": 1, "components": [{"type": 8, "custom_id": "place"}]});
    world
        .say(json!({"content": text, "components": [picker]}))
        .await;
    let path = format!("/channels/{}/messages", world.general_uuid);
    let shown = world.native(admin, "GET", &path, Value::Null).await;
    assert!(!shown.to_string().contains(&hidden), "{shown}");
    assert!(!shown.to_string().contains("staff"), "{shown}");

    let forward = json!({"message_reference": {
        "type": 1, "channel_id": number(&hidden), "message_id": number(secret["id"].as_str().unwrap())}});
    let path = format!("/channels/{}/messages", world.general);
    let reply = world.call("POST", &path, forward).await;
    assert!(reply.status.is_client_error(), "{}", reply.body);
}
