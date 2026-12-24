// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Messages laid out with the newer components: what a bot sends it reads back, what a
//! client gets, and what is refused.

use axum::body::Body;
use serde_json::{Value, json};

use super::description::is_a;
use super::files::{form, posted};
use super::interactions::{button, stage};
use super::support::ws::read_frame_of_type;
use super::world::World;

pub const V2: i64 = 1 << 15;
pub const PRIVATE: i64 = 64;

pub fn text(content: &str) -> Value {
    json!({"type": 10, "content": content})
}

pub fn laid_out(components: Value) -> Value {
    json!({"flags": V2, "components": components})
}

/// Every kind that needs no file.
fn everything() -> Value {
    json!([
        text("# Standings"),
        {"type": 17, "accent_color": 0x00d5_9f3c, "components": [
            {"type": 9, "components": [text("First"), text("Second")],
             "accessory": {"type": 2, "style": 3, "label": "Join", "custom_id": "join"}},
            {"type": 14, "divider": false, "spacing": 2},
            {"type": 9, "components": [text("With a picture")],
             "accessory": {"type": 11, "media": {"url": "https://example.com/a.png"},
                           "description": "A cup", "spoiler": true}},
            {"type": 1, "components": [{"type": 3, "custom_id": "pick",
                "options": [{"label": "One", "value": "1"}]}]}]},
        {"type": 12, "items": [{"media": {"url": "https://example.com/b.png"}}]},
        button("last"),
    ])
}

pub fn path_of(world: &World, message: &Value) -> String {
    let id = message["id"].as_str().unwrap();
    format!("/channels/{}/messages/{id}", world.general)
}

/// The newest message as the member's app gets it.
pub async fn seen(world: &World) -> Value {
    let path = format!("/channels/{}/messages?limit=1", world.general_uuid);
    world.member_reads(&path).await[0].clone()
}

#[tokio::test]
async fn a_bot_reads_back_the_layout_it_sent() {
    let world = World::start("layout-back").await;
    let sent = world.say(laid_out(everything())).await;
    is_a("MessageResponse", &sent);
    assert_eq!(sent["flags"].as_i64().unwrap() & V2, V2);
    assert_eq!(
        (&sent["content"], &sent["embeds"], &sent["attachments"]),
        (&json!(""), &json!([]), &json!([]))
    );
    let parts = &sent["components"];
    assert_eq!(parts[0]["content"], "# Standings");
    let frame = &parts[1];
    assert_eq!(
        (&frame["type"], &frame["accent_color"], &frame["spoiler"]),
        (&json!(17), &json!(0x00d5_9f3c), &json!(false))
    );
    let inside = &frame["components"];
    assert_eq!(inside[0]["components"][1]["content"], "Second");
    assert_eq!(inside[0]["accessory"]["custom_id"], "join");
    assert_eq!(inside[0]["accessory"]["style"], 3);
    assert_eq!(
        (&inside[1]["divider"], &inside[1]["spacing"]),
        (&json!(false), &json!(2))
    );
    let picture = &inside[2]["accessory"];
    assert_eq!(picture["media"]["url"], "https://example.com/a.png");
    assert_eq!(
        (&picture["description"], &picture["spoiler"]),
        (&json!("A cup"), &json!(true))
    );
    assert_eq!(inside[3]["components"][0]["custom_id"], "pick");
    assert_eq!(
        parts[2]["items"][0]["media"]["url"],
        "https://example.com/b.png"
    );
    assert_eq!(parts[3]["components"][0]["custom_id"], "last");
    assert_eq!(
        world.get(&path_of(&world, &sent)).await["components"],
        *parts
    );

    let mut again = world.say(laid_out(parts.clone())).await["components"].take();
    let mut parts = parts.clone();
    // A picture has a number of its own on each message.
    for shown in [&mut again, &mut parts] {
        shown[1]["components"][2]["accessory"]["media"]["id"].take();
        shown[2]["items"][0]["media"]["id"].take();
    }
    assert_eq!(again, parts, "sent on as it was read");
}

#[tokio::test]
async fn a_client_gets_the_layout_and_the_flat_message_beside_it() {
    let world = World::start("layout-client").await;
    world.say(laid_out(everything())).await;
    let shown = seen(&world).await;
    let layout = &shown["layout"];
    assert_eq!(layout[0], json!({"type": "text", "content": "# Standings"}));
    assert_eq!(layout[1]["type"], "container");
    assert!(
        layout[1]["accent"].is_string(),
        "one of the app's: {layout}"
    );
    let picture = &layout[1]["pieces"][2]["thumbnail"];
    assert_eq!(picture["description"], "A cup");
    assert!(
        !layout.to_string().contains("example.com"),
        "an address elsewhere never reaches a client: {layout}"
    );
    let content = shown["content"].as_str().unwrap();
    for said in ["Standings", "First", "Second", "With a picture"] {
        assert!(content.contains(said), "{said} in {content}");
    }
    let rows = shown["components"].to_string();
    for control in ["join", "pick", "last"] {
        assert!(rows.contains(control), "{control} in {rows}");
    }
}

#[tokio::test]
async fn files_named_in_a_layout_are_shown_where_it_names_them() {
    let world = World::start("layout-files").await;
    let payload = laid_out(json!([
        {"type": 12, "items": [{"media": {"url": "attachment://a.txt"}}]},
        {"type": 13, "file": {"url": "attachment://b.txt"}, "spoiler": true}]));
    let files = [("files[0]", "a.txt", "aa"), ("files[1]", "b.txt", "bbb")];
    let body = Body::from(form(&payload.to_string(), &files));
    let reply = world.raw(posted(&world, body)).await;
    assert_eq!(reply.status, 200, "{}", reply.body);
    let parts = &reply.body["components"];
    let file = &parts[1];
    assert_eq!(
        (&file["name"], &file["size"], &file["spoiler"]),
        (&json!("b.txt"), &json!(3), &json!(true))
    );
    assert!(file["file"]["url"].as_str().unwrap().starts_with("http"));
    let shown = seen(&world).await;
    let own = shown["attachments"].as_array().unwrap();
    assert_eq!(own.len(), 2, "an older app still lists both: {shown}");
    assert_eq!(shown["layout"][1]["type"], "file");
    let named = &shown["layout"][1]["attachment_id"];
    assert!(own.iter().any(|one| one["id"] == *named), "{shown}");

    let missing = laid_out(json!([
        {"type": 13, "file": {"url": "attachment://none.txt"}}]));
    let said = world
        .refused(
            ("POST", &format!("/channels/{}/messages", world.general)),
            missing,
            400,
            50035,
        )
        .await;
    let code = "UNFURLED_MEDIA_ITEM_REFERENCED_ATTACHMENT_NOT_FOUND";
    assert!(said.to_string().contains(code), "{said}");
}

#[tokio::test]
async fn what_does_not_fit_is_refused_as_discord_does() {
    let world = World::start("layout-refused").await;
    let path = format!("/channels/{}/messages", world.general);
    let many: Vec<Value> = (0..41).map(|_| text("x")).collect();
    let frame = |inner: Value| json!([{"type": 17, "components": inner}]);
    let section = |inner: Value| {
        json!([{"type": 9, "components": inner,
        "accessory": {"type": 2, "style": 1, "label": "a", "custom_id": "a"}}])
    };
    for (why, components) in [
        ("41 pieces", json!(many)),
        ("too long", json!([text(&"x".repeat(4001))])),
        ("no text", json!([text("")])),
        ("a frame in a frame", frame(frame(json!([text("x")])))),
        ("an empty frame", frame(json!([]))),
        (
            "four texts",
            section(json!([text("1"), text("2"), text("3"), text("4")])),
        ),
        (
            "nothing beside it",
            json!([{"type": 9, "components": [text("x")]}]),
        ),
        ("no pictures", json!([{"type": 12, "items": []}])),
        ("one name twice", json!([button("a"), button("a")])),
        (
            "not an address",
            json!([{"type": 12, "items": [{"media": {"url": "javascript:x"}}]}]),
        ),
    ] {
        let reply = world.call("POST", &path, laid_out(components)).await;
        assert_eq!(
            (reply.status.as_u16(), &reply.body["code"]),
            (400, &json!(50035)),
            "{why}: {}",
            reply.body
        );
    }
    let mut both = laid_out(json!([text("x")]));
    both["content"] = json!("y");
    world.refused(("POST", &path), both, 400, 50035).await;
    let without = json!({"components": [text("x")]});
    world.refused(("POST", &path), without, 400, 50035).await;
    assert_eq!(world.get(&path).await, json!([]), "nothing got through");
}

#[tokio::test]
async fn an_edit_replaces_the_layout_for_everyone_looking() {
    let mut stage = stage("layout-edit", json!({"name": "x", "description": "x"})).await;
    let mut client = stage.client().await;
    let sent = stage.world.say(laid_out(everything())).await;
    let path = path_of(&stage.world, &sent);
    let changed = json!({"components": [text("Over"), button("again")]});
    let edited = stage.world.ok("PATCH", &path, changed).await;
    assert_eq!(edited["flags"].as_i64().unwrap() & V2, V2, "it stays one");
    assert_eq!(edited["components"][0]["content"], "Over");
    let frame = read_frame_of_type(&mut client, "message.components").await;
    assert_eq!(frame["layout"][0]["content"], "Over", "{frame}");
    let shown = seen(&stage.world).await;
    assert_eq!(shown["layout"].as_array().unwrap().len(), 2);
    assert_eq!(shown["content"], "Over");

    let press = stage.press(&sent, "again", Value::Null).await;
    assert_eq!(press["message"]["components"], edited["components"]);
    let answer = json!({"type": 7, "data": {"components": [text("Pressed")]}});
    let reply = stage.answer(&press, answer).await;
    let after = &reply.body["resource"]["message"];
    assert_eq!(after["components"][0]["content"], "Pressed");

    let old = json!({"content": "plain"});
    let said = stage.world.refused(("PATCH", &path), old, 400, 50035).await;
    let code = "MESSAGE_CANNOT_USE_LEGACY_FIELDS_WITH_COMPONENTS_V2";
    assert!(said.to_string().contains(code), "{said}");
}

#[tokio::test]
async fn a_control_beside_a_text_can_be_pressed() {
    let mut stage = stage("layout-press", json!({"name": "x", "description": "x"})).await;
    let sent = stage.world.say(laid_out(everything())).await;
    let press = stage.press(&sent, "join", Value::Null).await;
    assert_eq!(press["data"]["custom_id"], "join");
    let choice = stage.press(&sent, "pick", json!(["1"])).await;
    assert_eq!(choice["data"]["values"], json!(["1"]));
}

#[tokio::test]
async fn a_private_answer_can_be_laid_out() {
    let mut stage = stage("layout-private", json!({"name": "x", "description": "x"})).await;
    let mut client = stage.client().await;
    let run = stage.run(json!([]), None).await;
    let mut data = laid_out(json!([text("Your hand"), button("play")]));
    data["flags"] = json!(V2 | PRIVATE);
    let reply = stage.answer(&run, json!({"type": 4, "data": data})).await;
    let message = &reply.body["resource"]["message"];
    assert_eq!(
        message["components"][0]["content"], "Your hand",
        "{message}"
    );
    let frame = read_frame_of_type(&mut client, "message.ephemeral").await;
    assert_eq!(frame["message"]["layout"][0]["content"], "Your hand");
    assert_eq!(frame["message"]["content"], "Your hand");
    let id = frame["message"]["id"].as_str().unwrap().to_owned();
    let press = stage.press_uuid(&id, "play", Value::Null).await;
    assert_eq!(press["message"]["components"], message["components"]);
}

#[tokio::test]
async fn an_answer_names_the_command_and_who_ran_it() {
    let mut stage = stage("via", json!({"name": "roll", "description": "x"})).await;
    let run = stage.run(json!([]), None).await;
    let data = laid_out(json!([text("Six")]));
    stage.answer(&run, json!({"type": 4, "data": data})).await;
    let shown = seen(&stage.world).await;
    let via = &shown["via_command"];
    assert_eq!(via["name"], "roll", "{shown}");
    let runner = stage.world.app.member.id.to_string();
    assert!(via.to_string().contains(&runner), "{via}");
    stage.world.say(json!({"content": "on its own"})).await;
    assert_eq!(seen(&stage.world).await["via_command"], Value::Null);
}
