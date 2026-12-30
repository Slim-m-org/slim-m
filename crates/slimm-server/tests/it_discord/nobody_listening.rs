// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A press and a filled-in form for a bot that has said goodbye (docs/discord-compat/design.md:
//! "refused when the bot has no session here, and otherwise it arrives").

use std::time::Duration;

use axum::http::StatusCode;
use serde_json::{Value, json};
use uuid::Uuid;

use super::interactions::{Stage, button, stage};
use super::support::app::call_as;
use super::support::ws::read_frame_of_type;

/// The bot ends its session, and the server has noticed.
async fn goodbye(stage: Stage) -> super::world::World {
    let Stage { world, live, .. } = stage;
    live.leave().await;
    let path = format!("/channels/{}/app-commands", world.general_uuid);
    let gone = async {
        while world.member_reads(&path).await[0]["offline"] != true {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    };
    tokio::time::timeout(Duration::from_secs(5), gone)
        .await
        .unwrap();
    world
}

async fn member_sends(world: &super::world::World, path: &str, body: Value) -> (StatusCode, Value) {
    let (router, member) = (&world.app.router, &world.app.member.token);
    call_as(router, "POST", path, member, Some(body)).await
}

#[tokio::test]
async fn a_command_is_refused_when_nobody_listens() {
    let stage = stage("away-command", json!({"name": "roll", "description": "x"})).await;
    let command = stage.command_uuid().await;
    let world = goodbye(stage).await;
    let path = format!(
        "/channels/{}/app-commands/{command}/run",
        world.general_uuid
    );
    let body = json!({"id": Uuid::now_v7(), "options": []});
    let (status, answer) = member_sends(&world, &path, body).await;
    assert_eq!(status, StatusCode::CONFLICT, "{answer}");
}

#[tokio::test]
async fn a_press_is_refused_when_nobody_listens() {
    let stage = stage("away-press", json!({"name": "game", "description": "x"})).await;
    let game = json!({"content": "Game", "components": [button("go")]});
    stage.world.say(game).await;
    let world = goodbye(stage).await;
    let path = format!("/channels/{}/messages", world.general_uuid);
    let listed = world.member_reads(&path).await;
    let mut shown = listed.as_array().unwrap().iter();
    let shown = shown.find(|one| one["content"] == "Game").unwrap();
    let path = format!("{path}/{}/interactions", shown["id"].as_str().unwrap());
    let body = json!({"id": Uuid::now_v7(), "custom_id": "go"});
    let (status, answer) = member_sends(&world, &path, body).await;
    assert_eq!(status, StatusCode::CONFLICT, "{answer}");
}

#[tokio::test]
async fn a_form_is_refused_and_can_be_sent_later_when_nobody_listens() {
    let mut stage = stage("away-form", json!({"name": "report", "description": "x"})).await;
    let mut client = stage.client().await;
    let sent = stage.run(json!([]), None).await;
    let modal = json!({"custom_id": "form", "title": "Report", "components": [
        {"type": 1, "components": [{"type": 4, "custom_id": "what", "label": "What", "style": 2}]}]});
    let reply = stage.answer(&sent, json!({"type": 9, "data": modal})).await;
    assert!(reply.status.is_success(), "{}", reply.body);
    let opened = read_frame_of_type(&mut client, "interaction.form").await;
    let form = opened["interaction_id"].as_str().unwrap().to_owned();
    let world = goodbye(stage).await;
    let path = format!(
        "/channels/{}/interactions/{form}/submit",
        world.general_uuid
    );
    let filled = || json!({"id": Uuid::now_v7(), "fields": {"what": "a long story"}});

    let (first, answer) = member_sends(&world, &path, filled()).await;
    let (_, again) = member_sends(&world, &path, filled()).await;
    assert_eq!(first, StatusCode::CONFLICT, "{answer}");
    assert_ne!(again["error"], "this form was already submitted");
}

/// Review probe: the bot was moved to this server's own API and listens there.
#[tokio::test]
async fn a_bot_that_changed_to_our_own_socket_is_pressed() {
    let stage = stage("moved-bot", json!({"name": "game", "description": "x"})).await;
    let game = json!({"content": "Game", "components": [button("go")]});
    stage.world.say(game).await;
    let world = goodbye(stage).await;
    let bot = world.bot.clone();
    let (_, ticket) = call_as(&world.app.router, "POST", "/auth/ws-ticket", &bot, None).await;
    let addr = super::support::ws::serve_router(world.app.router.clone()).await;
    let mut live = super::support::ws::connect(addr, ticket["ticket"].as_str().unwrap()).await;
    super::support::ws::settle(&mut live).await;
    let path = format!("/channels/{}/messages", world.general_uuid);
    let listed = world.member_reads(&path).await;
    let mut shown = listed.as_array().unwrap().iter();
    let shown = shown.find(|one| one["content"] == "Game").unwrap();
    let path = format!("{path}/{}/interactions", shown["id"].as_str().unwrap());
    let body = json!({"id": Uuid::now_v7(), "custom_id": "go"});
    let (status, answer) = member_sends(&world, &path, body).await;
    assert_eq!(status, StatusCode::OK, "{answer}");
}
