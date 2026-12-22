// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a bot may not see, it does not see through this API either.

use serde_json::{Value, json};

use super::interactions::button;
use super::socket::{EVERYTHING, Live};
use super::world::{World, number};

/// A channel only the owner sees.
async fn closed_channel(world: &World) -> String {
    let id = world.app.create_channel("staff").await;
    let roles = world
        .native(&world.app.admin.token, "GET", "/roles", Value::Null)
        .await;
    let everyone = roles
        .as_array()
        .unwrap()
        .iter()
        .find(|role| role["is_everyone"] == true);
    let everyone = everyone.unwrap()["id"].as_str().unwrap();
    let view = slimm_server::permissions::Permissions::VIEW_CHANNEL.bits();
    let path = format!("/channels/{id}/overwrites/role/{everyone}");
    let body = json!({"allow": 0, "deny": view});
    world
        .native(&world.app.admin.token, "PUT", &path, body)
        .await;
    id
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
