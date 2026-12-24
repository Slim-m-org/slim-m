// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The line "used /command" under a bot's answer: for people, and only where the bot
//! answered in public.

use serde_json::{Value, json};
use uuid::Uuid;

use super::interactions::{Stage, stage};
use super::layouts::{PRIVATE, seen};
use super::support::app::call;
use super::support::ws::read_frame_of_type;
use super::world::{PLAIN, make_bot};

async fn ran(name: &str) -> (Stage, Value) {
    let mut stage = stage(name, json!({"name": "secret", "description": "x"})).await;
    let run = stage.run(json!([]), None).await;
    (stage, run)
}

#[tokio::test]
async fn people_read_who_ran_a_command_and_another_bot_does_not() {
    let (stage, run) = ran("cause-bots").await;
    let world = &stage.world;
    let (other, _) = make_bot(&world.app, "other", PLAIN).await;
    let mut person = stage.client().await;
    let mut bot = stage.client_of(&other).await;
    let answer = json!({"type": 4, "data": {"content": "Six"}});
    let told = stage.answer(&run, answer).await;
    let runner = world.app.member.id.to_string();
    let theirs = &told.body["resource"]["message"]["interaction_metadata"];
    assert_eq!(theirs["user"]["username"], "member", "its own bot knows");

    let live = read_frame_of_type(&mut person, "message.created").await;
    assert_eq!(live["message"]["via_command"]["user_id"], runner, "{live}");
    let live = read_frame_of_type(&mut bot, "message.created").await;
    assert_eq!(live["message"]["content"], "Six");
    assert_eq!(live["message"]["via_command"], Value::Null, "{live}");

    let sent = &told.body["resource"]["message"];
    let path = super::layouts::path_of(world, sent);
    world.ok("PATCH", &path, json!({"content": "Seven"})).await;
    let live = read_frame_of_type(&mut person, "message.edited").await;
    assert_eq!(live["message"]["via_command"]["name"], "secret", "{live}");
    let live = read_frame_of_type(&mut bot, "message.edited").await;
    assert_eq!(live["message"]["via_command"], Value::Null, "{live}");

    let path = format!("/channels/{}/messages?limit=1", world.general_uuid);
    let listed = world.native(&other, "GET", &path, Value::Null).await;
    assert_eq!(listed[0]["content"], "Seven");
    assert_eq!(listed[0]["via_command"], Value::Null, "{listed}");
    assert_eq!(seen(world).await["via_command"]["name"], "secret");
}

#[tokio::test]
async fn a_command_that_was_answered_in_private_is_not_named_later() {
    for (how, first) in [
        (
            "told",
            json!({"type": 4, "data": {"content": "only you", "flags": PRIVATE}}),
        ),
        (
            "withdrawn",
            json!({"type": 4, "data": {"content": "only you", "flags": PRIVATE}}),
        ),
        ("promised", json!({"type": 5, "data": {"flags": PRIVATE}})),
    ] {
        let (stage, run) = ran(&format!("cause-private-{how}")).await;
        stage.answer(&run, first).await;
        let hook = stage.webhook(&run);
        if how == "promised" {
            let original = format!("{hook}/messages/@original");
            stage
                .world
                .ok("PATCH", &original, json!({"content": "only you"}))
                .await;
        }
        if how == "withdrawn" {
            let original = format!("{hook}/messages/@original");
            stage.world.ok("DELETE", &original, Value::Null).await;
        }
        let loud = json!({"content": "for everybody"});
        stage.world.ok("POST", &hook, loud).await;
        let shown = seen(&stage.world).await;
        assert_eq!(shown["content"], "for everybody");
        assert_eq!(shown["via_command"], Value::Null, "{how}: {shown}");
    }
}

#[tokio::test]
async fn a_native_bots_private_answer_keeps_the_command_private_too() {
    let (stage, _) = ran("cause-native").await;
    let world = &stage.world;
    let (id,): (Vec<u8>,) = sqlx::query_as("SELECT id FROM interactions")
        .fetch_one(&world.app.pool)
        .await
        .unwrap();
    let press = Uuid::from_slice(&id).unwrap();
    let channel = format!("/channels/{}", world.general_uuid);
    let quiet = json!({"interaction_id": press, "content": "only you"});
    let path = format!("{channel}/ephemeral-messages");
    world.native(&world.bot, "POST", &path, quiet).await;
    let loud = json!({"id": Uuid::now_v7(), "content": "all", "interaction_id": press});
    let path = format!("{channel}/messages");
    let said = call(
        &world.app.router,
        "POST",
        &path,
        Some(&world.bot),
        Some(loud),
    )
    .await;
    assert_eq!(said.0.as_u16(), 200, "{}", said.1);
    assert_eq!(seen(world).await["via_command"], Value::Null);
}

#[tokio::test]
async fn a_retry_does_not_blame_a_command_for_an_older_message() {
    let mut stage = stage("cause-older", json!({"name": "secret", "description": "x"})).await;
    let path = format!("/channels/{}/messages", stage.world.general_uuid);
    let bot = stage.world.bot.clone();
    let id = Uuid::now_v7();
    let mut body = json!({"id": id, "content": "on its own"});
    stage.world.native(&bot, "POST", &path, body.clone()).await;
    tokio::time::sleep(std::time::Duration::from_millis(5)).await;
    stage.run(json!([]), None).await;
    let (press,): (Vec<u8>,) = sqlx::query_as("SELECT id FROM interactions")
        .fetch_one(&stage.world.app.pool)
        .await
        .unwrap();
    body["interaction_id"] = json!(Uuid::from_slice(&press).unwrap());
    stage.world.native(&bot, "POST", &path, body).await;
    assert_eq!(seen(&stage.world).await["via_command"], Value::Null);
}
