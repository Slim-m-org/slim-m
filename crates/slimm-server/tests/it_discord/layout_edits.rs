// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Edits of a laid-out message: one that names no pieces leaves them alone, whatever else
//! it says, because that is how the libraries turn embeds off or keep mentions quiet.

use axum::body::Body;
use serde_json::{Value, json};

use super::files::{form, posted};
use super::interactions::{button, stage};
use super::layouts::{PRIVATE, V2, laid_out, path_of, seen, text};
use super::world::World;

const NO_EMBEDS: i64 = 1 << 2;

/// Bodies that say nothing about the pieces, and what sends them.
fn without_pieces() -> [(&'static str, Value); 6] {
    [
        (
            "edit(suppress=True) in discord.py",
            json!({"flags": V2 | NO_EMBEDS}),
        ),
        (
            "suppressEmbeds() in discord.js",
            json!({"flags": NO_EMBEDS}),
        ),
        ("no embeds", json!({"embeds": []})),
        ("no text", json!({"content": ""})),
        ("neither", json!({"content": null, "embeds": []})),
        ("quiet mentions", json!({"allowed_mentions": {"parse": []}})),
    ]
}

#[tokio::test]
async fn an_edit_that_names_no_pieces_leaves_the_layout() {
    let world = World::start("layout-edit-none").await;
    for (what, body) in without_pieces() {
        let pieces = json!([text("one"), {"type": 14}, button("a")]);
        let sent = world.say(laid_out(pieces)).await;
        let before = seen(&world).await;
        let path = path_of(&world, &sent);
        let edited = world.ok("PATCH", &path, body.clone()).await;
        assert_eq!(edited["components"], sent["components"], "{what}");
        let flags = edited["flags"].as_i64().unwrap();
        assert_eq!(flags & V2, V2, "{what}: it stays a layout");
        let suppressed = body["flags"].as_i64().unwrap_or(0) & NO_EMBEDS;
        assert_eq!(flags & NO_EMBEDS, suppressed, "{what}");
        let after = seen(&world).await;
        for part in ["layout", "components", "content"] {
            assert_eq!(after[part], before[part], "{what}: {part}");
        }
        let next = json!({"components": [text("two")]});
        let next = world.ok("PATCH", &path, next).await;
        assert_eq!(next["components"][0]["content"], "two", "{what}");
        assert_eq!(next["flags"].as_i64().unwrap(), flags, "{what}");
    }
}

#[tokio::test]
async fn an_empty_list_of_pieces_is_an_empty_message() {
    let world = World::start("layout-edit-empty").await;
    let sent = world.say(laid_out(json!([text("one")]))).await;
    let path = path_of(&world, &sent);
    for body in [json!({"components": []}), laid_out(json!([]))] {
        world.refused(("PATCH", &path), body, 400, 50006).await;
    }
    assert_eq!(seen(&world).await["layout"][0]["content"], "one");

    let plain = world.say(json!({"content": "plain"})).await;
    let path = path_of(&world, &plain);
    world
        .refused(("PATCH", &path), json!({"flags": V2}), 400, 50006)
        .await;
    assert_eq!(seen(&world).await["content"], "plain");

    let payload = laid_out(json!([])).to_string();
    let body = Body::from(form(&payload, &[("files[0]", "a.txt", "aa")]));
    let reply = world.raw(posted(&world, body)).await;
    assert_eq!(reply.body["code"], 50006, "{}", reply.body);
}

#[tokio::test]
async fn an_edit_may_leave_out_a_file_that_has_its_place_in_the_layout() {
    let world = World::start("layout-edit-files").await;
    let payload = laid_out(json!([{"type": 13, "file": {"url": "attachment://a.txt"}}]));
    let files = [("files[0]", "a.txt", "aa"), ("files[1]", "b.txt", "bbb")];
    let body = Body::from(form(&payload.to_string(), &files));
    let sent = world.raw(posted(&world, body)).await.body;
    let shown = sent["attachments"].as_array().unwrap();
    assert_eq!(shown.len(), 1, "a placed file is not listed too: {sent}");
    assert_eq!(shown[0]["filename"], "b.txt");
    let path = path_of(&world, &sent);
    let keep = json!([{"id": shown[0]["id"]}]);
    for body in [
        json!({"attachments": keep}),
        json!({"attachments": keep, "components": sent["components"]}),
    ] {
        let edited = world.ok("PATCH", &path, body).await;
        assert_eq!(edited["components"][0]["name"], "a.txt", "{edited}");
    }
    let without = json!({"attachments": []});
    world.refused(("PATCH", &path), without, 400, 50035).await;
}

#[tokio::test]
async fn a_private_layout_stays_through_such_an_edit_too() {
    let mut stage = stage(
        "layout-edit-private",
        json!({"name": "x", "description": "x"}),
    )
    .await;
    let run = stage.run(json!([]), None).await;
    let mut data = laid_out(json!([text("Your hand"), button("play")]));
    data["flags"] = json!(V2 | PRIVATE);
    let answer = json!({"type": 4, "data": data});
    assert_eq!(stage.answer(&run, answer).await.status, 200);
    let path = format!("{}/messages/@original", stage.webhook(&run));
    let before = stage.world.get(&path).await["components"].clone();
    for (what, body) in without_pieces() {
        let edited = stage.world.ok("PATCH", &path, body).await;
        assert_eq!(edited["components"], before, "{what}");
        assert_eq!(edited["flags"].as_i64().unwrap() & V2, V2, "{what}");
    }
    let empty = json!({"components": []});
    stage
        .world
        .refused(("PATCH", &path), empty, 400, 50006)
        .await;
    assert_eq!(stage.world.get(&path).await["components"], before);
}
