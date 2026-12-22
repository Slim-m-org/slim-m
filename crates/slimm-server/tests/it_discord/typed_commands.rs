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

#[tokio::test]
async fn a_command_for_a_bot_that_is_not_here_reaches_no_other() {
    let mut stage = stage("typed-nobody", json!({"name": "kick", "description": "x"})).await;
    make_bot(&stage.world.app, "native", PLAIN).await;
    let member = stage.world.app.member.token.clone();
    for name in ["nobody", "native", ""] {
        let text = format!("/kick@{name}");
        stage.world.person_says(&member, &text).await;
    }
    let names = stage.live.until_quiet().await;
    assert!(
        !names.contains(&"INTERACTION_CREATE".to_owned()),
        "{names:?}"
    );
    stage.world.person_says(&member, "/kick@helper").await;
    stage.interaction().await;
}

/// A newer bot gets no command meant for the first by registering for this server only, or by
/// giving a command it had before another name.
#[tokio::test]
async fn a_name_stays_with_the_bot_that_had_it_first() {
    let mut stage = stage("typed-first", json!({"name": "early", "description": "x"})).await;
    let world = &stage.world;
    let base = format!("/applications/{}/commands", world.bot_id);
    let (token, second) = make_bot(&world.app, "second", PLAIN).await;
    let theirs = format!(
        "/applications/{}/guilds/{}/commands",
        number(&second),
        world.guild
    );
    let old = json!({"name": "old", "description": "x"});
    let old = world.call_as(&token, "POST", &theirs, old).await.body;
    for name in ["ban", "mute"] {
        tokio::time::sleep(std::time::Duration::from_millis(2)).await;
        let command = json!({"name": name, "description": "x"});
        world.ok("POST", &base, command).await;
    }
    tokio::time::sleep(std::time::Duration::from_millis(2)).await;
    let ban = json!({"name": "ban", "description": "y"});
    assert_eq!(
        world.call_as(&token, "POST", &theirs, ban).await.status,
        201
    );
    let renamed = format!("{theirs}/{}", old["id"].as_str().unwrap());
    let mute = json!({"name": "mute"});
    assert_eq!(
        world.call_as(&token, "PATCH", &renamed, mute).await.status,
        200
    );

    let hints = format!("/channels/{}/bot-commands", world.general_uuid);
    let listed = world.member_reads(&hints).await;
    let mut names: Vec<_> = listed
        .as_array()
        .unwrap()
        .iter()
        .map(|one| one["name"].as_str().unwrap())
        .collect();
    names.sort_unstable();
    assert_eq!(names, ["ban", "ban@second", "early", "mute", "mute@second"]);
    let member = world.app.member.token.clone();
    for name in ["ban", "mute"] {
        stage.world.person_says(&member, &format!("/{name}")).await;
        assert_eq!(stage.interaction().await["data"]["name"], name);
    }
}

/// Whoever may not use the first bot's command must not reach the second's by the same words.
#[tokio::test]
async fn a_command_one_may_not_use_does_not_fall_to_another_bot() {
    let command = json!({"name": "ban", "description": "x", "default_member_permissions": "4"});
    let stage = stage("typed-fall", command).await;
    let (token, second) = make_bot(&stage.world.app, "second", PLAIN).await;
    let base = format!("/applications/{}/commands", number(&second));
    let command = json!({"name": "ban", "description": "y"});
    stage.world.call_as(&token, "POST", &base, command).await;
    let mut other = Live::open(listen(&stage.world).await, "").await;
    other.identify(&token, EVERYTHING).await;
    let member = &stage.world.app.member.token;
    stage.world.person_says(member, "/ban").await;
    let names = other.until_quiet().await;
    assert!(
        !names.contains(&"INTERACTION_CREATE".to_owned()),
        "{names:?}"
    );
}
