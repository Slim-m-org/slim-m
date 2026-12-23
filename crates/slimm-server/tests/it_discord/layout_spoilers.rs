// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a layout hides is hidden wherever the message is shown without it, and a bot still
//! reads its files under the names it gave them.

use axum::body::Body;
use serde_json::{Value, json};
use uuid::Uuid;

use super::files::{form, posted};
use super::interactions::{button, stage};
use super::layouts::{PRIVATE, V2, laid_out, path_of, seen, text};
use super::support::ws::{assert_no_frame_of_type, read_frame_of_type};
use super::world::World;

fn shown_as(name: &str, hidden: bool) -> Value {
    json!({"type": 13, "file": {"url": format!("attachment://{name}")}, "spoiler": hidden})
}

/// The files of a message as an older app lists them, each with whether it is hidden.
pub fn files(message: &Value) -> Vec<(String, bool)> {
    let listed = message["attachments"].as_array().unwrap().iter();
    let mut files: Vec<_> = listed
        .map(|one| {
            let name = one["filename"].as_str().unwrap().to_owned();
            (name, one["spoiler"].as_bool().unwrap_or(false))
        })
        .collect();
    files.sort();
    files
}

fn all(names: [&str; 4], hidden: [bool; 4]) -> Vec<(String, bool)> {
    let names = names.iter().map(|name| (*name).to_owned());
    names.zip(hidden).collect()
}

const FILES: [(&str, &str, &str); 4] = [
    ("files[0]", "a.txt", "a"),
    ("files[1]", "b.txt", "bb"),
    ("files[2]", "c.txt", "ccc"),
    ("files[3]", "SPOILER_d.txt", "dddd"),
];
const NAMES: [&str; 4] = ["a.txt", "b.txt", "c.txt", "d.txt"];

#[tokio::test]
async fn a_file_the_layout_hides_is_a_spoiler_everywhere() {
    let world = World::start("layout-hidden-files").await;
    let layout = |hidden: bool| {
        json!([
            shown_as("a.txt", hidden),
            {"type": 17, "spoiler": hidden, "components": [text("x"), shown_as("b.txt", false)]},
            // Shown openly once, it is no secret.
            shown_as("c.txt", true),
            shown_as("c.txt", false),
            shown_as("SPOILER_d.txt", false),
        ])
    };
    let payload = laid_out(layout(true)).to_string();
    let sent = world
        .raw(posted(&world, Body::from(form(&payload, &FILES))))
        .await;
    assert_eq!(sent.status, 200, "{}", sent.body);
    let shown = seen(&world).await;
    let expected = all(NAMES, [true, true, false, true]);
    assert_eq!(files(&shown), expected);
    assert_eq!(shown["layout"][4]["spoiler"], true, "by its name: {shown}");

    let parts = &sent.body["components"];
    assert_eq!(parts[0]["name"], "a.txt", "as it was sent: {parts}");
    assert_eq!(parts[1]["components"][1]["name"], "b.txt");
    assert_eq!(parts[4]["name"], "SPOILER_d.txt");
    assert_eq!(parts[4]["spoiler"], false, "what the bot said: {parts}");

    let path = path_of(&world, &sent.body);
    let same = json!({"components": parts});
    let edited = world.ok("PATCH", &path, same).await;
    assert_eq!(edited["components"][0]["name"], "a.txt");
    assert_eq!(files(&seen(&world).await), expected);

    let open = json!({"components": layout(false)});
    let edited = world.ok("PATCH", &path, open).await;
    assert_eq!(edited["components"][4]["name"], "SPOILER_d.txt");
    let shown = seen(&world).await;
    assert_eq!(files(&shown), all(NAMES, [false, false, false, true]));
}

#[tokio::test]
async fn an_open_app_hears_of_a_file_that_a_new_layout_shows() {
    let stage = stage("layout-shows", json!({"name": "x", "description": "x"})).await;
    let layout = |hidden: bool| laid_out(json!([shown_as("a.txt", hidden)])).to_string();
    let body = Body::from(form(&layout(true), &FILES[..1]));
    let sent = stage.world.raw(posted(&stage.world, body)).await;
    assert_eq!(sent.status, 200, "{}", sent.body);
    let path = path_of(&stage.world, &sent.body);
    let mut client = stage.client().await;

    let same = json!({"components": sent.body["components"]});
    stage.world.ok("PATCH", &path, same).await;
    assert_no_frame_of_type(&mut client, "message.attachments").await;

    let open = json!({"components": [shown_as("a.txt", false)]});
    stage.world.ok("PATCH", &path, open).await;
    let frame = read_frame_of_type(&mut client, "message.attachments").await;
    assert_eq!(files(&frame), [("a.txt".to_owned(), false)], "{frame}");
}

#[tokio::test]
async fn a_native_bots_spoiler_is_one_in_its_layout() {
    let world = World::start("layout-native-spoiler").await;
    let path = format!("/channels/{}/messages", world.general_uuid);
    let body = Body::from(form("{}", &FILES[..2]));
    assert_eq!(world.raw(posted(&world, body)).await.status, 200);
    let listed = seen(&world).await["attachments"].clone();
    let ids = [&listed[0]["id"], &listed[1]["id"]];
    let body = json!({
        "id": Uuid::now_v7(), "content": "",
        "attachment_ids": ids, "spoiler_attachment_ids": [ids[0]],
        "layout": [
            {"type": "file", "attachment_id": ids[0]},
            {"type": "gallery", "items": [
                {"attachment_id": ids[0]}, {"attachment_id": ids[1], "spoiler": true}]},
        ],
    });
    let sent = world.native(&world.bot, "POST", &path, body).await;
    assert_eq!(sent["layout"][0]["spoiler"], true, "{sent}");
    assert_eq!(sent["layout"][1]["items"][0]["spoiler"], true);
    let hidden = files(&seen(&world).await);
    assert!(hidden.iter().all(|(_, hidden)| *hidden), "{hidden:?}");
}

#[tokio::test]
async fn the_flat_form_says_nothing_of_a_hidden_control() {
    let world = World::start("layout-hidden-controls").await;
    let hidden = json!({"type": 17, "spoiler": true, "components": [
        {"type": 9, "components": [text("In the hall")], "accessory":
            {"type": 2, "style": 1, "label": "Arrest the butler", "custom_id": "arrest"}},
        {"type": 1, "components": [{"type": 3, "custom_id": "who",
            "options": [{"label": "The butler", "value": "b"}]}]}]});
    world.say(laid_out(json!([hidden, button("open")]))).await;
    let shown = seen(&world).await;
    assert_eq!(shown["content"], "||In the hall||");
    let rows = shown["components"].to_string();
    assert!(!rows.contains("butler") && rows.contains("open"), "{rows}");

    let picture = json!({"type": 12, "items": [{"media": {"url": "https://example.com/a.png"},
        "description": "The butler", "spoiler": true}]});
    let sent = world.say(laid_out(json!([picture]))).await;
    let shown = seen(&world).await;
    assert_eq!(shown["content"], "Hidden picture", "never an empty message");
    assert_eq!(sent["content"], "", "which the bot did not write");
    assert_eq!(sent["flags"].as_i64().unwrap() & V2, V2);
}

#[tokio::test]
async fn a_private_layout_hides_its_files_too() {
    let mut stage = stage(
        "layout-hidden-private",
        json!({"name": "x", "description": "x"}),
    )
    .await;
    let mut client = stage.client().await;
    // Both have to be able to fetch it, which a message with the same file sees to.
    let body = Body::from(form("{}", &FILES[..1]));
    assert_eq!(
        stage.world.raw(posted(&stage.world, body)).await.status,
        200
    );
    let id = seen(&stage.world).await["attachments"][0]["id"].clone();
    let run = stage.run(json!([]), None).await;
    let data = json!({"content": "x", "flags": PRIVATE});
    stage.answer(&run, json!({"type": 4, "data": data})).await;
    let first = read_frame_of_type(&mut client, "message.ephemeral").await;
    let path = format!("/channels/{}/ephemeral-messages", stage.world.general_uuid);
    let press = &first["message"]["in_reply_to_id"];
    let body = |hidden: bool| {
        json!({"interaction_id": press, "content": "", "attachment_ids": [id],
            "layout": [{"type": "file", "attachment_id": id, "spoiler": hidden}]})
    };
    let bot = &stage.world.bot;
    let sent = stage.world.native(bot, "POST", &path, body(true)).await;
    assert_eq!(sent["attachments"][0]["spoiler"], true, "{sent}");
    let path = format!("{path}/{}", sent["id"].as_str().unwrap());
    let mut shown = body(false);
    shown.as_object_mut().unwrap().remove("interaction_id");
    let changed = stage.world.native(bot, "PUT", &path, shown).await;
    assert_ne!(changed["attachments"][0]["spoiler"], true, "{changed}");
}
