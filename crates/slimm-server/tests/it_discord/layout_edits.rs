// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Edits of a laid-out message: one that names no pieces leaves them alone, whatever else
//! it says, because that is how the libraries turn embeds off or keep mentions quiet.

use axum::body::Body;
use serde_json::{Value, json};

use super::files::{form, posted};
use super::interactions::{button, stage};
use super::layout_spoilers::files;
use super::layouts::{PRIVATE, V2, laid_out, path_of, seen, text};
use super::webhooks::{MANAGES, address, make};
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
        // Older apps get the picture as an embed, which hiding the embeds must not take off.
        let picture =
            json!({"type": 12, "items": [{"media": {"url": "https://example.com/a.png"}}]});
        let pieces = json!([text("one"), {"type": 14}, picture, button("a")]);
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
        for part in ["layout", "components", "content", "embeds"] {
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
    let sent = [("files[0]", "a.txt", "aa"), ("files[1]", "b.txt", "bbb")];
    let body = Body::from(form(&payload.to_string(), &sent));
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
    let edited = world.ok("PATCH", &path, json!({"attachments": []})).await;
    assert_eq!(edited["attachments"], json!([]));
    assert_eq!(edited["components"][0]["name"], "a.txt", "{edited}");
    assert_eq!(files(&seen(&world).await), [("a.txt".to_owned(), false)]);
}

#[tokio::test]
async fn an_edit_brings_new_files_beside_a_layout_or_into_it() {
    let world = World::start("layout-edit-new-files").await;
    let placed = |name: &str, hidden: bool| json!({"type": 13, "file": {"url": format!("attachment://{name}")}, "spoiler": hidden});
    let sent = world.say(laid_out(json!([text("one")]))).await;
    let path = path_of(&world, &sent);

    let beside = [("files[0]", "a.txt", "aa")];
    let edited = world.form(("PATCH", &path), json!({}), &beside).await;
    assert_eq!(edited.status, 200, "{}", edited.body);
    let listed = &edited.body["attachments"];
    assert_eq!(listed[0]["filename"], "a.txt");
    assert_eq!(edited.body["components"][0]["content"], "one", "it stays");
    assert_eq!(seen(&world).await["layout"][0]["content"], "one");

    let pieces = json!({"components": [placed("b.txt", true), placed("a.txt", false)]});
    let into = [("files[0]", "b.txt", "bbb")];
    let edited = world.form(("PATCH", &path), pieces, &into).await;
    assert_eq!(edited.status, 200, "{}", edited.body);
    let parts = &edited.body["components"];
    assert_eq!(
        (&parts[0]["name"], &parts[1]["name"]),
        (&json!("b.txt"), &json!("a.txt"))
    );
    assert_eq!(edited.body["attachments"], json!([]), "both have a place");
    let expected = [("a.txt".to_owned(), false), ("b.txt".to_owned(), true)];
    assert_eq!(files(&seen(&world).await), expected);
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

#[tokio::test]
async fn a_bots_own_webhook_posts_a_layout_and_changes_it() {
    let world = World::with("layout-webhook", MANAGES).await;
    let hook = make(&world, "Bridge").await;
    let path = format!("{}?wait=true", address(&hook));
    let sent = world
        .bare("POST", &path, laid_out(json!([text("one")])))
        .await;
    assert_eq!(sent.status, 200, "{}", sent.body);
    assert_eq!(sent.body["components"][0]["content"], "one");
    let id = sent.body["id"].as_str().unwrap();
    let path = format!("{}/messages/{id}", address(&hook));
    let quiet = json!({"allowed_mentions": {"parse": []}});
    for (body, said) in [
        (quiet, "one"),
        (json!({"components": [text("two")]}), "two"),
    ] {
        let edited = world.bare("PATCH", &path, body).await;
        assert_eq!(edited.status, 200, "{}", edited.body);
        assert_eq!(edited.body["components"][0]["content"], said);
        assert_eq!(seen(&world).await["layout"][0]["content"], said);
    }
}
