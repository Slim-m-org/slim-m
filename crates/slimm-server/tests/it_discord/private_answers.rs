// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Answers only one person sees, which keep their buttons, menus and embeds.

use serde_json::{Value, json};

use super::interactions::{button, stage};
use super::support::ws::read_frame_of_type;

const PRIVATE: i64 = 64;

#[tokio::test]
async fn a_private_answer_keeps_its_controls_and_they_work() {
    let mut stage = stage("private", json!({"name": "secret", "description": "x"})).await;
    let mut client = stage.client().await;

    let sent = stage.run(json!([]), None).await;
    let data = json!({"flags": PRIVATE, "embeds": [{"title": "Your hand"}], "components": [button("play")]});
    let reply = stage.answer(&sent, json!({"type": 4, "data": data})).await;
    let message = &reply.body["resource"]["message"];
    assert_eq!(message["flags"].as_i64().unwrap() & PRIVATE, PRIVATE);
    assert_eq!(
        message["components"][0]["components"][0]["custom_id"],
        "play"
    );

    let frame = read_frame_of_type(&mut client, "message.ephemeral").await;
    let shown = &frame["message"];
    assert_eq!(shown["embeds"][0]["title"], "Your hand", "{frame}");
    let sent_row = &shown["components"][0];
    assert!(sent_row.to_string().contains("play"), "{frame}");
    let listed = stage
        .world
        .get(&format!("/channels/{}/messages", stage.world.general))
        .await;
    assert_eq!(listed, json!([]), "nobody else ever reads it");

    let uuid = shown["id"].as_str().unwrap().to_owned();
    let press = stage.press_uuid(&uuid, "play", Value::Null).await;
    assert_eq!(press["message"]["embeds"][0]["title"], "Your hand");
    let changed = json!({"content": "Played", "embeds": [], "components": []});
    let reply = stage
        .answer(&press, json!({"type": 7, "data": changed}))
        .await;
    assert_eq!(reply.body["resource"]["message"]["content"], "Played");
    let frame = read_frame_of_type(&mut client, "message.ephemeral").await;
    assert_eq!(
        (&frame["message"]["id"], &frame["message"]["content"]),
        (&json!(uuid), &json!("Played"))
    );
}

#[tokio::test]
async fn a_private_promise_is_kept_privately() {
    let mut stage = stage(
        "private-defer",
        json!({"name": "secret", "description": "x"}),
    )
    .await;
    let sent = stage.run(json!([]), None).await;
    stage
        .answer(&sent, json!({"type": 5, "data": {"flags": PRIVATE}}))
        .await;
    let original = format!("{}/messages/@original", stage.webhook(&sent));
    let world = &stage.world;
    let filled = world
        .ok(
            "PATCH",
            &original,
            json!({"content": "psst", "components": [button("a")]}),
        )
        .await;
    assert_eq!(filled["flags"].as_i64().unwrap() & PRIVATE, PRIVATE);
    assert_eq!(world.get(&original).await["content"], "psst");
    assert_eq!(
        world
            .get(&format!("/channels/{}/messages", world.general))
            .await,
        json!([])
    );
}

#[tokio::test]
async fn someone_elses_private_buttons_do_not_work() {
    let mut stage = stage(
        "private-other",
        json!({"name": "secret", "description": "x"}),
    )
    .await;
    let sent = stage.run(json!([]), None).await;
    let data = json!({"flags": PRIVATE, "content": "x", "components": [button("a")]});
    let reply = stage.answer(&sent, json!({"type": 4, "data": data})).await;
    let number = reply.body["resource"]["message"]["id"]
        .as_str()
        .unwrap()
        .parse()
        .unwrap();
    let (guess, _) = slimm_discord::ids::Snowflake(number).uuid_range();
    let world = &stage.world;
    let path = format!(
        "/channels/{}/messages/{guess}/interactions",
        world.general_uuid
    );
    let body = json!({"id": uuid::Uuid::now_v7(), "custom_id": "a"});
    let admin = &world.app.admin.token;
    let (status, _) = world.app.call("POST", &path, admin, Some(body)).await;
    assert_eq!(status, 404);
}

#[tokio::test]
async fn a_private_button_is_one_persons_in_one_channel() {
    let mut stage = stage("private-whose", json!({"name": "s", "description": "x"})).await;
    let mut client = stage.client().await;
    let sent = stage.run(json!([]), None).await;
    let data = json!({"flags": PRIVATE, "content": "x", "components": [button("a")]});
    stage.answer(&sent, json!({"type": 4, "data": data})).await;
    let frame = read_frame_of_type(&mut client, "message.ephemeral").await;
    let id = frame["message"]["id"].as_str().unwrap().to_owned();
    let other = stage.world.app.create_channel("elsewhere").await;
    let app = &stage.world.app;
    for (channel, token) in [
        (&other, &app.member.token),
        (&stage.world.general_uuid, &app.admin.token),
    ] {
        let path = format!("/channels/{channel}/messages/{id}/interactions");
        let body = json!({"id": uuid::Uuid::now_v7(), "custom_id": "a"});
        let (status, said) = app.call("POST", &path, token, Some(body)).await;
        assert_eq!(status, 404, "{said}");
    }
    stage.press_uuid(&id, "a", Value::Null).await;
}
