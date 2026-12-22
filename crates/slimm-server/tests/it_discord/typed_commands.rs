// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Commands from a client that can only send text.

use serde_json::{Value, json};
use uuid::Uuid;

use super::interactions::{Stage, stage};
use super::socket::{EVERYTHING, Live, listen};
use super::support::ws::read_frame_of_type;
use super::world::{PLAIN, World, make_bot, number};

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

/// Sends `text` as the member; the answer, whatever it is.
async fn try_saying(stage: &Stage, id: Uuid, text: &str) -> (u16, Value) {
    let world = &stage.world;
    let path = format!("/channels/{}/messages", world.general_uuid);
    let body = json!({"id": id, "content": text});
    let token = &world.app.member.token;
    let (status, said) = world.app.call("POST", &path, token, Some(body)).await;
    (status.as_u16(), said)
}

async fn count(stage: &Stage, sql: &'static str) -> i64 {
    let found = sqlx::query_scalar(sql).fetch_one(&stage.world.app.pool);
    found.await.unwrap()
}

#[tokio::test]
async fn a_command_for_a_bot_that_is_away_is_refused_by_its_name() {
    let options = json!([{"type": 3, "name": "text", "description": "x"}]);
    let command = json!({"name": "note", "description": "x", "options": options});
    let world = World::start("typed-away").await;
    let base = format!("/applications/{}/commands", world.bot_id);
    world.ok("POST", &base, command).await;
    let member = world.app.member.token.clone();
    let offers = format!("/channels/{}/app-commands", world.general_uuid);
    let offered = world.member_reads(&offers).await;
    assert_eq!(offered[0]["offline"], true);

    let run = format!("{offers}/{}/run", offered[0]["id"].as_str().unwrap());
    let send = format!("/channels/{}/messages", world.general_uuid);
    let ran = json!({"id": Uuid::now_v7(), "options": []});
    let typed = json!({"id": Uuid::now_v7(), "content": "/note a long text"});
    for (path, body) in [(run, ran), (send.clone(), typed)] {
        let (status, said) = world.app.call("POST", &path, &member, Some(body)).await;
        assert_eq!(
            (status.as_u16(), &said["code"]),
            (409, &json!("command_refused"))
        );
        let reason = said["error"].as_str().unwrap();
        assert!(
            reason.contains("helper") && reason.contains("note"),
            "{reason}"
        );
    }
    assert_eq!(world.member_reads(&send).await, json!([]));
    let stored: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM messages")
        .fetch_one(&world.app.pool)
        .await
        .unwrap();
    assert_eq!(stored, 0, "the same id may be sent again");
}

#[tokio::test]
async fn nobody_but_its_author_learns_of_a_typed_command() {
    let options = json!([{"type": 3, "name": "text", "description": "x"}]);
    let command = json!({"name": "vent", "description": "x", "options": options});
    let mut stage = stage("typed-trace", command).await;
    let mut author = stage.client().await;
    let mut other = stage.client_of(&stage.world.app.admin.token).await;
    let id = Uuid::now_v7();
    let (status, answer) = try_saying(&stage, id, "/vent about my boss").await;
    assert_eq!((status, &answer["deleted"]), (200, &json!(true)));
    stage.interaction().await;
    let frame = read_frame_of_type(&mut author, "message.deleted").await;
    assert_eq!(frame["message_id"], json!(id));
    // Whatever comes first must be about the next message, not about the command.
    stage
        .world
        .person_says(&stage.world.app.admin.token, "after")
        .await;
    loop {
        let frame = super::support::ws::read_frame(&mut other).await;
        assert!(!frame.to_string().contains(&id.to_string()), "{frame}");
        if frame["type"] == "message.created" {
            break;
        }
    }
    let kept: String = sqlx::query_scalar("SELECT content FROM messages WHERE id = ?")
        .bind(id)
        .fetch_one(&stage.world.app.pool)
        .await
        .unwrap();
    assert_eq!(kept, "", "the text is written nowhere");
    assert_eq!(count(&stage, "SELECT COUNT(*) FROM message_ops").await, 0);
}

/// What a crash between storing a command and handing it over leaves behind.
#[tokio::test]
async fn a_repeated_send_hands_over_a_command_that_never_arrived() {
    let options = json!([{"type": 4, "name": "sides", "description": "x"}]);
    let command = json!({"name": "roll", "description": "x", "options": options});
    let mut stage = stage("typed-crash", command).await;
    let id = Uuid::now_v7();
    try_saying(&stage, id, "/roll 6").await;
    let first = stage.interaction().await;
    sqlx::query("UPDATE interactions SET handed_over_at = NULL")
        .execute(&stage.world.app.pool)
        .await
        .unwrap();
    for _ in 0..2 {
        let (status, answer) = try_saying(&stage, id, "/roll 6").await;
        assert_eq!((status, &answer["deleted"]), (200, &json!(true)));
    }
    let again = stage.interaction().await;
    assert_eq!(
        (&again["id"], &again["data"]),
        (&first["id"], &first["data"])
    );
    let more = stage.live.until_quiet().await;
    assert!(!more.contains(&"INTERACTION_CREATE".to_owned()), "{more:?}");
    assert_eq!(count(&stage, "SELECT COUNT(*) FROM interactions").await, 1);
}

#[tokio::test]
async fn a_command_goes_to_one_part_of_a_bot_that_runs_in_several() {
    let stage = stage("typed-shards", json!({"name": "x", "description": "x"})).await;
    let world = &stage.world;
    let addr = listen(world).await;
    let (mut zero, mut one) = (Live::open(addr, "").await, Live::open(addr, "").await);
    zero.identify_as(&world.bot, EVERYTHING, [0, 2]).await;
    one.identify_as(&world.bot, EVERYTHING, [1, 2]).await;
    try_saying(&stage, Uuid::now_v7(), "/x").await;
    let got = [zero.until_quiet().await, one.until_quiet().await];
    let interactions = got.iter().map(|names| {
        let these = names.iter().filter(|name| *name == "INTERACTION_CREATE");
        these.count()
    });
    let mut counts: Vec<_> = interactions.collect();
    counts.sort_unstable();
    assert_eq!(counts, [0, 1], "{got:?}");
}

#[tokio::test]
async fn a_command_is_offered_only_where_its_bot_meant_it() {
    let world = World::start("typed-places").await;
    let base = format!("/applications/{}", world.bot_id);
    let guild = format!("{base}/guilds/{}/commands", world.guild);
    let base = format!("{base}/commands");
    for (name, contexts) in [
        ("here", json!([0])),
        ("alone", json!([1])),
        ("both", json!([0, 1])),
    ] {
        let command = json!({"name": name, "description": "x", "contexts": contexts});
        world.ok("POST", &base, command).await;
    }
    let command = json!({"name": "local", "description": "x"});
    world.ok("POST", &guild, command).await;
    let open = format!("/dms/{}", world.bot_uuid);
    let member = &world.app.member.token;
    let dm = world.native(member, "POST", &open, Value::Null).await;
    let dm = dm["id"].as_str().or(dm["channel_id"].as_str()).unwrap();
    let mut found = Vec::new();
    for channel in [world.general_uuid.as_str(), dm] {
        let offers = world
            .member_reads(&format!("/channels/{channel}/app-commands"))
            .await;
        let offers = offers.as_array().unwrap().iter();
        let mut names: Vec<_> = offers
            .map(|one| one["name"].as_str().unwrap().to_owned())
            .collect();
        names.sort_unstable();
        found.push(names);
    }
    assert_eq!(
        found,
        [vec!["both", "here", "local"], vec!["alone", "both"]]
    );
}

#[tokio::test]
async fn a_command_changed_or_taken_back_is_so_at_once() {
    let mut stage = stage("typed-change", json!({"name": "one", "description": "x"})).await;
    let member = stage.world.app.member.token.clone();
    stage.world.person_says(&member, "/one").await;
    stage.interaction().await;
    let app = &stage.world.bot_id;
    let path = format!(
        "/applications/{app}/guilds/{}/commands/{}",
        stage.world.guild,
        stage.command["id"].as_str().unwrap()
    );
    let renamed = json!({"name": "two"});
    stage.world.ok("PATCH", &path, renamed).await;
    let said = stage.world.person_says(&member, "/one").await;
    assert_eq!(said["deleted"], Value::Null);
    stage.world.person_says(&member, "/two").await;
    assert_eq!(stage.interaction().await["data"]["name"], "two");
    stage.world.ok("DELETE", &path, Value::Null).await;
    let said = stage.world.person_says(&member, "/two").await;
    assert_eq!(said["deleted"], Value::Null);
}
