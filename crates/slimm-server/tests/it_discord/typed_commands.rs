// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Commands from a client that can only send text.

use serde_json::{Value, json};
use uuid::Uuid;

use super::interactions::stage;
use super::socket::{EVERYTHING, Live, listen};
use super::world::{PLAIN, make_bot, number};

#[tokio::test]
async fn typed_text_runs_the_command_and_leaves_no_message() {
    let options = json!([
        {"type": 6, "name": "who", "description": "x", "required": true},
        {"type": 4, "name": "days", "description": "x"},
        {"type": 3, "name": "why", "description": "x"}]);
    let mut stage = stage(
        "typed",
        json!({"name": "ban", "description": "x", "options": options}),
    )
    .await;
    let member = stage.world.app.member.token.clone();
    let sent = stage
        .world
        .person_says(&member, "/ban @admin 3 being too loud")
        .await;
    let run = stage.interaction().await;
    let given = run["data"]["options"].as_array().unwrap();
    let values: Vec<&Value> = given.iter().map(|one| &one["value"]).collect();
    let admin = super::world::number(&stage.world.app.admin.id.to_string());
    assert_eq!(values, [&json!(admin), &json!(3), &json!("being too loud")]);
    let path = format!("/channels/{}/messages", stage.world.general_uuid);
    assert_eq!(stage.world.member_reads(&path).await, json!([]));
    assert!(
        !stage
            .live
            .until_quiet()
            .await
            .contains(&"MESSAGE_CREATE".to_owned())
    );

    // A client that lost the reply sends the same again, and runs nothing twice.
    let again = json!({"id": sent["id"], "content": "/ban @admin 3 being too loud"});
    stage.world.native(&member, "POST", &path, again).await;
    assert!(
        !stage
            .live
            .until_quiet()
            .await
            .contains(&"INTERACTION_CREATE".to_owned())
    );
}

#[tokio::test]
async fn a_wrong_command_says_what_is_missing_and_an_unknown_one_is_text() {
    let options = json!([{"type": 4, "name": "sides", "description": "x", "required": true}]);
    let stage = stage(
        "typed-wrong",
        json!({"name": "roll", "description": "x", "options": options}),
    )
    .await;
    let world = &stage.world;
    let path = format!("/channels/{}/messages", world.general_uuid);
    for (text, status) in [("/roll", 400), ("/roll many", 400), ("/shrug", 200)] {
        let body = json!({"id": Uuid::now_v7(), "content": text});
        let (got, said) = world
            .app
            .call("POST", &path, &world.app.member.token, Some(body))
            .await;
        assert_eq!(got, status, "{text}: {said}");
    }
    assert_eq!(world.member_reads(&path).await.as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn the_composer_is_offered_the_command() {
    let options = json!([{"type": 1, "name": "add", "description": "x"}, {"type": 1, "name": "drop", "description": "x"}]);
    let stage = stage(
        "typed-list",
        json!({"name": "role", "description": "Roles", "options": options}),
    )
    .await;
    let path = format!("/channels/{}/bot-commands", stage.world.general_uuid);
    let listed = stage.world.member_reads(&path).await;
    let one = &listed[0];
    assert_eq!(
        (&one["prefix"], &one["name"], &one["offline"]),
        (&json!("/"), &json!("role"), &json!(false))
    );
    assert_eq!(one["options"][0]["choices"], json!(["add", "drop"]));
}

#[tokio::test]
async fn a_command_for_moderators_is_neither_offered_nor_run() {
    let command =
        json!({"name": "purge", "description": "x", "default_member_permissions": "8192"});
    let mut stage = stage("typed-rights", command).await;
    let path = format!("/channels/{}/app-commands", stage.world.general_uuid);
    assert_eq!(stage.world.member_reads(&path).await, json!([]));
    let admin = stage.world.app.admin.token.clone();
    let offered = stage.world.native(&admin, "GET", &path, Value::Null).await;
    assert_eq!(offered[0]["name"], "purge");
    let run = format!("{path}/{}/run", offered[0]["id"].as_str().unwrap());
    let body = json!({"id": Uuid::now_v7(), "options": []});
    let world = &stage.world;
    let (status, _) = world
        .app
        .call("POST", &run, &world.app.member.token, Some(body.clone()))
        .await;
    assert_eq!(status, 404);
    world.native(&admin, "POST", &run, body).await;
    stage.interaction().await;
}

#[tokio::test]
async fn two_bots_with_the_same_command_both_work() {
    let mut stage = stage("typed-twice", json!({"name": "play", "description": "x"})).await;
    let (token, second) = make_bot(&stage.world.app, "second", PLAIN).await;
    let base = format!("/applications/{}/commands", number(&second));
    let command = json!({"name": "play", "description": "y"});
    let made = stage.world.call_as(&token, "POST", &base, command).await;
    assert_eq!(made.status, 201);
    let mut other = Live::open(listen(&stage.world).await, "").await;
    other.identify(&token, EVERYTHING).await;

    let path = format!("/channels/{}/bot-commands", stage.world.general_uuid);
    let listed = stage.world.member_reads(&path).await;
    let names: Vec<_> = listed
        .as_array()
        .unwrap()
        .iter()
        .map(|one| &one["name"])
        .collect();
    assert_eq!(names, [&json!("play"), &json!("play@second")]);
    let member = stage.world.app.member.token.clone();
    stage.world.person_says(&member, "/play").await;
    assert_eq!(stage.interaction().await["data"]["id"], stage.command["id"]);
    stage.world.person_says(&member, "/play@second").await;
    let sent = other.next("INTERACTION_CREATE").await;
    assert_eq!(sent["data"]["id"], made.body["id"]);
    let answer = format!(
        "/interactions/{}/{}/callback",
        sent["id"].as_str().unwrap(),
        sent["token"].as_str().unwrap()
    );
    let data = json!({"type": 4, "data": {"content": "mine", "flags": 64}});
    let reply = stage.world.call_as(&token, "POST", &answer, data).await;
    assert!(reply.status.is_success(), "{}", reply.body);
}
