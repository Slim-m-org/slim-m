// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What holds a layout to its message: who may send one, what may stand beside it, which
//! controls work, and what a retry may change.

use serde_json::{Value, json};
use uuid::Uuid;

use super::interactions::stage;
use super::layouts::seen;
use super::support::app::call;
use super::support::ws::read_frame_of_type;
use super::world::World;

/// A native call that may fail.
async fn tried(world: &World, token: &str, asked: (&str, &str), body: Value) -> (u16, Value) {
    let (status, said) = call(&world.app.router, asked.0, asked.1, Some(token), Some(body)).await;
    (status.as_u16(), said)
}

fn sent(more: Value) -> Value {
    let mut body = json!({"id": Uuid::now_v7(), "content": "",
        "layout": [{"type": "text", "content": "panel"}]});
    for (field, value) in more.as_object().unwrap() {
        body[field] = value.clone();
    }
    body
}

fn native_button(id: &str) -> Value {
    json!({"label": "Go", "style": "primary", "custom_id": id})
}

#[tokio::test]
async fn a_layout_comes_from_a_bot_and_stands_alone() {
    let world = World::start("layout-alone").await;
    let path = format!("/channels/{}/messages", world.general_uuid);
    let member = &world.app.member.token;
    let said = world.person_says(member, "mine").await;
    let theirs = format!("{path}/{}", said["id"].as_str().unwrap());
    for asked in [("POST", path.as_str()), ("PATCH", theirs.as_str())] {
        let (status, _) = tried(&world, member, asked, sent(json!({}))).await;
        assert_eq!(status, 403, "{asked:?}");
    }
    assert_eq!(seen(&world).await["layout"], Value::Null);

    let of_bot = world
        .native(&world.bot, "POST", &path, sent(json!({})))
        .await;
    let own = format!("{path}/{}", of_bot["id"].as_str().unwrap());
    for beside in [
        json!({"content": "x"}),
        json!({"embeds": [{"title": "x"}]}),
        json!({"components": [{"buttons": [native_button("a")]}]}),
    ] {
        let (status, _) = tried(&world, &world.bot, ("POST", &path), sent(beside.clone())).await;
        assert_eq!(status, 400, "{beside}");
        if beside["components"].is_null() {
            let edit = sent(beside.clone());
            let (status, _) = tried(&world, &world.bot, ("PATCH", &own), edit).await;
            assert_eq!(status, 400, "an edit with {beside}");
        }
    }
    let rows = json!({"components": [{"buttons": [native_button("a")]}]});
    let controls = format!("{own}/components");
    let (status, said) = tried(&world, &world.bot, ("PUT", &controls), rows).await;
    assert_eq!(status, 400, "its controls are part of the layout: {said}");
    assert_eq!(seen(&world).await["components"], json!([]));
}

#[tokio::test]
async fn a_control_that_an_older_app_does_not_show_still_works() {
    let mut stage = stage("layout-many", json!({"name": "x", "description": "x"})).await;
    let menu = |n: usize| {
        json!({"type": "row", "select": {"custom_id": format!("menu{n}"),
            "options": [{"label": "One", "value": "1"}]}})
    };
    let layout: Vec<Value> = (0..7).map(menu).collect();
    let path = format!("/channels/{}/messages", stage.world.general_uuid);
    let bot = stage.world.bot.clone();
    let body = sent(json!({"layout": layout}));
    let message = stage.world.native(&bot, "POST", &path, body).await;
    assert_eq!(message["components"].as_array().unwrap().len(), 5);
    let id = message["id"].as_str().unwrap();
    let press = stage.press_uuid(id, "menu6", json!(["1"])).await;
    assert_eq!(press["data"]["custom_id"], "menu6");
}

#[tokio::test]
async fn a_retry_does_not_lay_out_a_message_that_says_something_else() {
    let world = World::start("layout-retry").await;
    let path = format!("/channels/{}/messages", world.general_uuid);
    let id = Uuid::now_v7();
    let first = json!({"id": id, "content": "hello"});
    world.native(&world.bot, "POST", &path, first).await;
    let row = json!({"type": "row", "buttons": [native_button("go")]});
    let other = json!([{"type": "text", "content": "other"}, row]);
    let retry = sent(json!({"id": id, "layout": other}));
    let answer = world.native(&world.bot, "POST", &path, retry).await;
    for shown in [answer, seen(&world).await] {
        assert_eq!(shown["content"], "hello");
        assert_eq!(shown["layout"], Value::Null, "{shown}");
        assert_eq!(shown["components"], json!([]), "{shown}");
    }
    // A first attempt that stored the words and then failed is finished by the next one.
    let same = json!([{"type": "text", "content": "hello"}, row]);
    let retry = sent(json!({"id": id, "layout": same}));
    world.native(&world.bot, "POST", &path, retry).await;
    let shown = seen(&world).await;
    assert_eq!(shown["layout"][0]["content"], "hello", "{shown}");
    assert_eq!(shown["components"][0]["buttons"][0]["custom_id"], "go");
}

#[tokio::test]
async fn a_message_sent_for_a_press_ends_its_wait_and_names_no_command() {
    let mut stage = stage("layout-answer", json!({"name": "x", "description": "x"})).await;
    let mut client = stage.client().await;
    let path = format!("/channels/{}/messages", stage.world.general_uuid);
    let bot = stage.world.bot.clone();
    let layout = json!([{"type": "row", "buttons": [native_button("go")]}]);
    let body = sent(json!({"layout": layout}));
    let message = stage.world.native(&bot, "POST", &path, body).await;
    let id = message["id"].as_str().unwrap();
    stage.press_uuid(id, "go", Value::Null).await;
    let pressed: Vec<(Vec<u8>,)> = sqlx::query_as("SELECT id FROM interactions")
        .fetch_all(&stage.world.app.pool)
        .await
        .unwrap();
    let press = Uuid::from_slice(&pressed[0].0).unwrap();
    let answer = json!({"id": Uuid::now_v7(), "content": "done", "interaction_id": press});
    stage.world.native(&bot, "POST", &path, answer).await;
    let frame = read_frame_of_type(&mut client, "interaction.answered").await;
    assert_eq!(frame["interaction_id"], press.to_string(), "{frame}");
    let shown = seen(&stage.world).await;
    assert_eq!(shown["content"], "done");
    assert_eq!(shown["via_command"], Value::Null, "a press is no command");
}
