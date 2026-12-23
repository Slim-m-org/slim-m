// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What bots send that is not quite what Discord's description says, and that Discord takes
//! all the same. Each case is what a real bot sent, tried against Discord on 2026-12-22.

use axum::body::Body;
use axum::http::Request;
use serde_json::{Value, json};
use tower::ServiceExt;

use super::interactions::{Stage, stage, stage_in};
use super::world::World;

fn wrong_at<'a>(reply: &'a Value, path: &str) -> &'a Value {
    let place = reply["errors"].pointer(path).unwrap_or(&Value::Null);
    &place["_errors"][0]["code"]
}

/// The flag that makes an answer private counts in every form that a message's flags may have.
#[tokio::test]
async fn an_answer_is_private_when_its_flags_come_as_text() {
    let mut stage = stage("text-flags", json!({"name": "x", "description": "x"})).await;
    for kind in [4, 5] {
        let sent = stage.run(json!([]), None).await;
        let answer = json!({"type": kind, "data": {"content": "a", "flags": "64"}});
        let said = stage.answer(&sent, answer).await;
        assert_eq!(said.status, 200, "{}", said.body);
        let about = &said.body["interaction"];
        assert_eq!(about["response_message_ephemeral"], true, "{kind}");
    }
    let path = format!("/channels/{}/messages", stage.world.general_uuid);
    assert_eq!(stage.world.member_reads(&path).await, json!([]));
}

/// JDA writes the places of a command as text, so none of its commands was ever on offer.
#[tokio::test]
async fn a_command_whose_places_are_numbers_in_text_is_on_offer() {
    let command = json!({"name": "ping", "description": "x",
        "contexts": ["0"], "integration_types": ["0"]});
    let mut stage = stage("text-places", command).await;
    assert_eq!(stage.command["contexts"], json!([0]));
    assert_eq!(stage.command["integration_types"], json!([0]));
    let ran = stage.run(json!([]), None).await;
    assert_eq!(ran["data"]["name"], "ping");
}

#[tokio::test]
async fn a_number_option_takes_choices_that_spell_a_number() {
    let world = World::start("text-choices").await;
    let base = format!("/applications/{}/commands", world.bot_id);
    let command = |kind: u8, value: Value| {
        json!([{"name": "set", "description": "x", "options": [{"type": kind, "name": "to",
            "description": "x", "choices": [{"name": "One", "value": value}]}]}])
    };
    for (kind, sent, kept) in [
        (4, json!("5"), json!(5)),
        (10, json!("0.5"), json!(0.5)),
        (4, json!(5.0), json!(5)),
    ] {
        let made = world.ok("PUT", &base, command(kind, sent)).await;
        assert_eq!(made[0]["options"][0]["choices"][0]["value"], kept);
    }
    for (kind, sent) in [(4, json!("five")), (4, json!("0.5")), (3, json!(5))] {
        let reply = world.call("PUT", &base, command(kind, sent.clone())).await;
        assert_eq!(reply.status.as_u16(), 400, "{kind} {sent}");
    }
}

/// An edit is read like a new command.
#[tokio::test]
async fn an_edited_command_takes_numbers_as_text_too() {
    let world = World::start("text-edit").await;
    let base = format!("/applications/{}/commands", world.bot_id);
    let made = json!({"name": "set", "description": "x"});
    let made = world.ok("POST", &base, made).await;
    let one = format!("{base}/{}", made["id"].as_str().unwrap());
    let option = json!({"type": 4, "name": "to", "description": "x", "min_value": "1",
        "choices": [{"name": "One", "value": "5"}]});
    let change = json!({"contexts": ["0"], "options": [option]});
    let after = world.ok("PATCH", &one, change).await;
    assert_eq!(after["contexts"], json!([0]));
    let option = &after["options"][0];
    assert_eq!(
        (&option["min_value"], &option["choices"][0]["value"]),
        (&json!(1), &json!(5))
    );
}

/// The apps of everybody in a channel read one list of all commands, so nothing in it may be
/// of a type they do not expect.
#[tokio::test]
async fn what_is_no_number_is_refused_and_an_old_one_is_not_shown() {
    let command = json!({"name": "set", "description": "x", "options": [
        {"type": 4, "name": "to", "description": "x", "max_value": 9}]});
    let stage = stage("no-number", command).await;
    let world = &stage.world;
    let base = format!(
        "/applications/{}/guilds/{}/commands",
        world.bot_id, world.guild
    );
    let one = format!("{base}/{}", stage.command["id"].as_str().unwrap());
    let bound = |field: &str, value: Value| {
        let mut option = json!({"type": 4, "name": "to", "description": "x"});
        option[field] = value;
        json!({"name": "set", "description": "x", "options": [option]})
    };
    for (path, body) in [
        ("/options/0/min_value", bound("min_value", json!("x"))),
        ("/options/0/max_value", bound("max_value", json!({"a": 1}))),
        ("/contexts/0", json!({"contexts": ["x"]})),
        ("/contexts/0", json!({"contexts": [1.5]})),
        ("/contexts/0", json!({"contexts": ["9"]})),
        ("/contexts", json!({"contexts": "0"})),
        ("/integration_types/0", json!({"integration_types": [2]})),
    ] {
        let reply = world.call("PATCH", &one, body).await;
        assert_eq!(reply.status, 400, "{path}");
        assert!(wrong_at(&reply.body, path).is_string(), "{}", reply.body);
    }

    let old = json!({"name": "set", "description": "x", "contexts": [0, "x"], "options": [
        {"type": 4, "name": "to", "description": "x", "min_value": "x", "max_value": "9"}]});
    sqlx::query("UPDATE discord_commands SET body = ?")
        .bind(old.to_string())
        .execute(&world.app.pool)
        .await
        .unwrap();
    let path = format!("/channels/{}/app-commands", world.general_uuid);
    let offered = world.member_reads(&path).await;
    let shown = json!([{"type": 4, "name": "to", "description": "x", "max_value": 9}]);
    assert_eq!(offered[0]["options"], shown);
    let own = world.get(&base).await;
    assert_eq!(
        (&own[0]["options"], &own[0]["contexts"]),
        (&shown, &json!([0]))
    );
    let after = world.ok("PATCH", &one, json!({"description": "y"})).await;
    assert_eq!(
        (&after["description"], &after["options"]),
        (&json!("y"), &shown)
    );
}

/// What a bot sent by mistake is not sent back to it.
#[tokio::test]
async fn a_refusal_is_short_however_long_the_value_was() {
    let world = World::start("long-value").await;
    let path = format!("/channels/{}/messages", world.general);
    let long = "x".repeat(100_000);
    for body in [
        json!({"content": [long]}),
        json!({"components": long}),
        json!({"embeds": [{"color": long}]}),
    ] {
        let reply = world.call("POST", &path, body).await;
        assert_eq!(reply.status, 400);
        assert!(reply.body.to_string().len() < 500, "{}", reply.body);
    }
}

#[tokio::test]
async fn a_suggested_number_may_come_as_text() {
    let options = json!([{"type": 4, "name": "id", "description": "x", "autocomplete": true}]);
    let command = json!({"name": "track", "description": "x", "options": options});
    let mut stage = stage("text-suggestions", command).await;
    let id = stage.command_uuid().await;
    let path = format!(
        "/channels/{}/app-commands/{id}/suggestions",
        stage.world.general_uuid
    );
    let body = json!({"options": [{"name": "id", "type": 4, "value": "1", "focused": true}]});
    let (router, token) = (
        stage.world.app.router.clone(),
        stage.world.app.member.token.clone(),
    );
    let asking = tokio::spawn(async move {
        super::support::app::call(&router, "POST", &path, Some(&token), Some(body)).await
    });
    let question = stage.interaction().await;
    let choices = json!([{"name": "Word", "value": "word"}, {"name": "Twelve", "value": "12"},
        {"name": "Inexact", "value": "9007199254740993"}]);
    let answer = json!({"type": 8, "data": {"choices": choices}});
    stage.answer(&question, answer).await;
    let (_, said) = asking.await.unwrap();
    assert_eq!(said["choices"], json!([{"name": "Twelve", "value": 12}]));
}

#[tokio::test]
async fn an_embed_field_may_be_empty_but_not_missing() {
    let world = World::start("empty-field").await;
    let fields = json!([{"name": "Links", "value": ""}, {"name": "", "value": "below"}]);
    let said = world.say(json!({"embeds": [{"fields": fields}]})).await;
    let shown = &said["embeds"][0]["fields"];
    assert_eq!(
        (&shown[0]["value"], &shown[1]["name"]),
        (&json!(""), &json!(""))
    );
    let path = format!("/channels/{}/messages?limit=1", world.general_uuid);
    let native = world.member_reads(&path).await;
    assert_eq!(native[0]["embeds"][0]["fields"][0]["value"], "\u{200B}");

    let path = format!("/channels/{}/messages", world.general);
    let body = json!({"embeds": [{"fields": [{"name": "Links"}, {"name": "a", "value": null}]}]});
    let refused = world.call("POST", &path, body).await;
    for field in ["0", "1"] {
        let at = format!("/embeds/0/fields/{field}/value");
        assert_eq!(wrong_at(&refused.body, &at), "BASE_TYPE_REQUIRED");
    }
}

#[tokio::test]
async fn numbers_and_text_stand_in_for_each_other_in_a_message() {
    let world = World::start("loose-message").await;
    let button = json!({"type": 2, "style": "1", "label": 5, "custom_id": 7, "disabled": "false"});
    let said = world
        .say(json!({"content": 12, "tts": "false",
            "embeds": [{"title": 5, "color": "65459", "fields": [{"name": 1, "value": true}]}],
            "components": [{"type": 1, "components": [button]}]}))
        .await;
    assert_eq!(said["content"], "12");
    let embed = &said["embeds"][0];
    assert_eq!(
        (&embed["title"], &embed["color"]),
        (&json!("5"), &json!(65459))
    );
    assert_eq!(embed["fields"][0]["value"], "True");
    let shown = &said["components"][0]["components"][0];
    assert_eq!(
        (&shown["label"], &shown["custom_id"]),
        (&json!("5"), &json!("7"))
    );
}

fn link(url: &str) -> Value {
    let button = json!({"type": 2, "style": 5, "label": "Profile", "url": url});
    json!({"content": "x", "components": [{"type": 1, "components": [button]}]})
}

#[tokio::test]
async fn a_link_into_discords_app_is_taken_and_opens_nothing_here() {
    let world = World::start("discord-link").await;
    let list = format!("/channels/{}/messages?limit=1", world.general_uuid);
    for url in ["discord://-/users/1", "https://me:pw@example.org/"] {
        let said = world.say(link(url)).await;
        let path = format!(
            "/channels/{}/messages/{}",
            world.general,
            said["id"].as_str().unwrap()
        );
        let read = world.get(&path).await;
        for shown in [&said, &read] {
            let button = &shown["components"][0]["components"][0];
            assert_eq!((&button["url"], &button["style"]), (&json!(url), &json!(5)));
            assert!(button.get("custom_id").is_none() && button.get("disabled").is_none());
        }
        let native = world.member_reads(&list).await;
        let button = &native[0]["components"][0]["buttons"][0];
        assert_eq!(
            (&button["label"], &button["disabled"]),
            (&json!("Profile"), &json!(true))
        );
        assert!(!native.to_string().contains(url), "{native}");
    }
}

#[tokio::test]
async fn a_link_reads_back_as_it_was_written() {
    let world = World::start("link-back").await;
    let said = world.say(link("http://Example.org")).await;
    let button = &said["components"][0]["components"][0];
    assert_eq!(button["url"], "http://Example.org");
}

#[tokio::test]
async fn other_schemes_are_refused_by_name() {
    let world = World::start("bad-links").await;
    let path = format!("/channels/{}/messages", world.general);
    for (url, code) in [
        ("javascript:alert(1)", "URL_TYPE_INVALID_SCHEME"),
        ("file:///etc/passwd", "URL_TYPE_INVALID_SCHEME"),
        ("example.org", "URL_TYPE_INVALID_SCHEME"),
        ("https://example.org/a b", "URL_TYPE_INVALID_URL"),
        ("", "COMPONENT_URL_REQUIRED"),
    ] {
        let refused = world.call("POST", &path, link(url)).await;
        assert_eq!(refused.status.as_u16(), 400, "{url}");
        assert_eq!(
            wrong_at(&refused.body, "/components/0/components/0/url"),
            code,
            "{url}"
        );
    }
}

/// A press on the button that stands in for such a link must not reach the bot.
#[tokio::test]
async fn nobody_presses_a_dead_link() {
    let command = json!({"name": "x", "description": "x"});
    let stage: Stage = stage_in(World::start("dead-press").await, command).await;
    let world = &stage.world;
    world.say(link("discord://-/users/1")).await;
    let list = format!("/channels/{}/messages?limit=1", world.general_uuid);
    let native = world.member_reads(&list).await;
    let press = format!(
        "/channels/{}/messages/{}/interactions",
        world.general_uuid,
        native[0]["id"].as_str().unwrap()
    );
    let id = &native[0]["components"][0]["buttons"][0]["custom_id"];
    let body = json!({"id": uuid::Uuid::now_v7(), "custom_id": id});
    let member = &world.app.member.token;
    let (status, said) =
        super::support::app::call(&world.app.router, "POST", &press, Some(member), Some(body))
            .await;
    assert!(status.is_client_error(), "{status} {said}");
}

/// Whatever the bot calls its own buttons, and in whichever order they come.
#[tokio::test]
async fn a_dead_link_stands_beside_any_button_of_the_bots() {
    let world = World::start("dead-beside").await;
    let dead = link("discord://-/users/1")["components"][0]["components"][0].clone();
    let own = json!({"type": 2, "style": 1, "label": "own", "custom_id": "dead-link-0"});
    for row in [json!([own, dead]), json!([dead, own])] {
        let sent = json!({"content": "x", "components": [{"type": 1, "components": row}]});
        let said = world.say(sent).await;
        let shown = &said["components"][0]["components"];
        let ids = |field: &str| {
            let buttons = shown.as_array().unwrap().iter();
            buttons
                .filter_map(|one| one.get(field).cloned())
                .collect::<Vec<_>>()
        };
        assert_eq!(ids("custom_id"), ["dead-link-0"]);
        assert_eq!(ids("url"), ["discord://-/users/1"]);
    }
}

#[tokio::test]
async fn an_applications_description_is_what_the_bot_says_about_itself() {
    let world = World::start("describe").await;
    let text = format!("Powered by\nsomething {}", "long ".repeat(60));
    let changed = json!({"description": text, "tags": ["fun"]});
    let app = world.ok("PATCH", "/applications/@me", changed).await;
    let kept = app["description"].as_str().unwrap();
    assert!(kept.starts_with("Powered by something long"), "{kept}");
    let person = format!("/users?ids={}", world.bot_uuid);
    let people = world.member_reads(&person).await;
    assert_eq!(people[0]["about"], kept);

    let other = world
        .ok("PATCH", "/applications/@me", json!({"tags": []}))
        .await;
    assert_eq!(other["description"], kept, "a change of something else");
    let own = format!("/applications/{}", world.bot_id);
    let same = world.ok("PATCH", &own, json!({"description": "New"})).await;
    assert_eq!(same["description"], "New");
    let none = ("PATCH", "/applications/123");
    world.refused(none, json!({}), 404, 10002).await;
    let away = json!({"interactions_endpoint_url": "https://example.org/hook"});
    let refused = world.call("PATCH", "/applications/@me", away).await;
    assert_eq!(refused.status.as_u16(), 400);
}

/// YAGPDB takes back a deferred answer and says what it has to say after it. Not tried against
/// Discord, where only a person can start an interaction: discord.js offers it as `deleteReply`.
#[tokio::test]
async fn a_deferred_answer_can_be_taken_back_before_it_came() {
    let mut stage = stage("defer-back", json!({"name": "slow", "description": "x"})).await;
    for flags in [0, 64] {
        let sent = stage.run(json!([]), None).await;
        let later = json!({"type": 5, "data": {"flags": flags}});
        assert_eq!(stage.answer(&sent, later).await.status, 200);
        let original = format!("{}/messages/@original", stage.webhook(&sent));
        let world = &stage.world;
        world.ok("DELETE", &original, Value::Null).await;
        for method in ["GET", "DELETE"] {
            let gone = (method, original.as_str());
            world.refused(gone, Value::Null, 404, 10008).await;
        }
        let said = json!({"content": "After all"});
        let said = world.ok("POST", &stage.webhook(&sent), said).await;
        assert_eq!(
            (&said["content"], &said["flags"]),
            (&json!("After all"), &json!(0))
        );
    }
}

/// Sending an answer and taking it back at the same moment: one of the two gets it.
#[tokio::test]
async fn a_deferred_answer_belongs_to_whoever_took_it_first() {
    let mut stage = stage("defer-once", json!({"name": "slow", "description": "x"})).await;
    let sent = stage.run(json!([]), None).await;
    let later = json!({"type": 5, "data": {"flags": 64}});
    assert_eq!(stage.answer(&sent, later).await.status, 200);
    let original = format!("{}/messages/@original", stage.webhook(&sent));
    let world = &stage.world;

    // A private poll is refused only once the answer is on its way.
    let poll = json!({"question": {"text": "Q"}, "answers": [
        {"poll_media": {"text": "a"}}, {"poll_media": {"text": "b"}}]});
    let refused = world.call("PATCH", &original, json!({"poll": poll})).await;
    assert_eq!(refused.status, 400, "{}", refused.body);
    assert_eq!(world.get(&original).await["flags"], 64 | 128);

    let store = &world.app.store;
    let id = sqlx::query_scalar("SELECT interaction_id FROM discord_interactions");
    let id = id.fetch_one(&world.app.pool).await.unwrap();
    let both = tokio::join!(
        store.take_discord_promise(id),
        store.take_discord_promise(id)
    );
    let taken = [both.0.unwrap(), both.1.unwrap()];
    assert_eq!(taken.iter().flatten().count(), 1);
    // So who comes too late is told, and the message that is being sent stays.
    let late = ("DELETE", original.as_str());
    world.refused(late, Value::Null, 404, 10008).await;
    let (promised, is_private) = taken.into_iter().flatten().next().unwrap();
    assert!(is_private);
    for _ in 0..20 {
        store.promise_discord_original(id, promised).await.unwrap();
        let many = (0..8).map(|_| store.take_discord_promise(id));
        let many = futures_util::future::join_all(many).await;
        let taken = many.into_iter().filter_map(|one| one.unwrap());
        assert_eq!(taken.count(), 1);
    }
    store.promise_discord_original(id, promised).await.unwrap();
    let kept = world
        .ok("PATCH", &original, json!({"content": "psst"}))
        .await;
    assert_eq!(kept["content"], "psst");
}

/// A caller that hangs up while its message is on the way does not take the answer with it.
#[tokio::test]
async fn a_deferred_answer_is_given_to_a_caller_who_hangs_up_too() {
    let mut stage = stage("defer-gone", json!({"name": "slow", "description": "x"})).await;
    let sent = stage.run(json!([]), None).await;
    stage.answer(&sent, json!({"type": 5})).await;
    let original = format!("{}/messages/@original", stage.webhook(&sent));
    let world = &stage.world;
    // Long enough to hang up in the middle of it.
    let slow = "CREATE TRIGGER slow AFTER INSERT ON messages BEGIN
        SELECT COUNT(*) FROM sqlite_master a, sqlite_master b, (SELECT 1 FROM sqlite_master LIMIT 8)
        WHERE a.name || b.name <> ''; END";
    sqlx::query(slow).execute(&world.app.pool).await.unwrap();
    let request = Request::patch(format!("/api/v10{original}"))
        .header("content-type", "application/json")
        .body(Body::from(r#"{"content": "Done"}"#));
    let asking = tokio::spawn(world.app.router.clone().oneshot(request.unwrap()));
    let waiting = "SELECT COUNT(*) FROM discord_interactions WHERE promised_id IS NOT NULL";
    let mut is_taken = false;
    while !is_taken {
        let left = sqlx::query_scalar::<_, i64>(waiting).fetch_one(&world.app.pool);
        is_taken = left.await.unwrap() == 0;
    }
    asking.abort();
    let mut said = Value::Null;
    for _ in 0..100 {
        said = world.call("GET", &original, Value::Null).await.body;
        if said["content"] == "Done" {
            return;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    panic!("the answer is lost: {said}");
}
