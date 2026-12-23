// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Changing the files of a message that was sent, and hiding what its links show.

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use super::hidden::deny;
use super::socket::{EVERYTHING, Live};
use super::world::{PLAIN, World, number};

fn names(message: &Value) -> Vec<&str> {
    let files = message["attachments"].as_array().unwrap();
    let names = files.iter().map(|file| file["filename"].as_str().unwrap());
    names.collect()
}

/// A message with `a.txt`, described, and `b.txt`; and its address.
async fn with_two(world: &World) -> (Value, String) {
    let path = format!("/channels/{}/messages", world.general);
    let payload = json!({"content": "two", "attachments": [{"id": 0, "description": "first"}]});
    let files = [("files[0]", "a.txt", "aaa"), ("files[1]", "b.txt", "bbb")];
    let sent = world.form(("POST", &path), payload, &files).await.body;
    assert_eq!(names(&sent), ["a.txt", "b.txt"], "{sent}");
    let path = format!("{path}/{}", sent["id"].as_str().unwrap());
    (sent, path)
}

#[tokio::test]
async fn new_files_join_the_old_ones_unless_the_edit_says_which_stay() {
    let world = World::start("edit-files").await;
    let (sent, path) = with_two(&world).await;
    let mut live = Live::start(&world, EVERYTHING).await;

    let more = [("files[0]", "c.txt", "ccc")];
    let edited = world.form(("PATCH", &path), json!({}), &more).await.body;
    assert_eq!(names(&edited), ["a.txt", "b.txt", "c.txt"]);
    assert_eq!(edited["content"], "two");
    assert_eq!(edited["attachments"][0]["description"], "first");
    assert_eq!(names(&live.next("MESSAGE_UPDATE").await), names(&edited));

    let keep = json!({"attachments": [
        {"id": sent["attachments"][1]["id"], "description": "second"}, {"id": 0}]});
    let other = [("files[0]", "SPOILER_d.txt", "ddd")];
    let edited = world.form(("PATCH", &path), keep, &other).await.body;
    assert_eq!(names(&edited), ["b.txt", "SPOILER_d.txt"]);
    assert_eq!(edited["attachments"][0]["description"], "second");
    assert_eq!(world.get(&path).await["attachments"], edited["attachments"]);

    let shown = format!("/channels/{}/messages", world.general_uuid);
    let shown = world.member_reads(&shown).await;
    assert_eq!(names(&shown[0]), ["b.txt", "d.txt"]);
    assert_eq!(shown[0]["attachments"][1]["spoiler"], true);
}

#[tokio::test]
async fn an_edit_takes_files_away_and_never_leaves_an_empty_message() {
    let world = World::start("edit-files-away").await;
    let (_, path) = with_two(&world).await;
    let edited = world.ok("PATCH", &path, json!({"attachments": []})).await;
    assert_eq!(names(&edited), [""; 0]);

    let (_, path) = with_two(&world).await;
    let edited = world.ok("PATCH", &path, json!({"content": ""})).await;
    assert_eq!((names(&edited).len(), &edited["content"]), (2, &json!("")));
    let none = json!({"attachments": []});
    world.refused(("PATCH", &path), none, 400, 50006).await;
    assert_eq!(names(&world.get(&path).await).len(), 2);
}

#[tokio::test]
async fn new_files_need_the_right_to_send_files() {
    let world = World::with("edit-files-right", 0).await;
    deny(&world, &world.general_uuid, Permissions::ATTACH_FILES).await;
    let sent = world.say(json!({"content": "words"})).await;
    let id = sent["id"].as_str().unwrap();
    let path = format!("/channels/{}/messages/{id}", world.general);
    let files = [("files[0]", "a.txt", "aaa")];
    let reply = world.form(("PATCH", &path), json!({}), &files).await;
    assert_eq!(
        (reply.status.as_u16(), &reply.body["code"]),
        (403, &json!(50013))
    );
    assert_eq!(names(&world.get(&path).await), [""; 0]);
}

#[tokio::test]
async fn a_moderating_bot_hides_the_links_of_anybody_and_changes_nothing_else() {
    let world = World::start("suppress").await;
    let token = &world.app.member.token;
    let said = world.person_says(token, "see https://example.org").await;
    let id = number(said["id"].as_str().unwrap());
    let path = format!("/channels/{}/messages/{id}", world.general);
    let hidden = world.ok("PATCH", &path, json!({"flags": 4})).await;
    assert_eq!(hidden["flags"], 4);
    assert_eq!(hidden["content"], "see https://example.org");
    let shown = format!("/channels/{}/messages", world.general_uuid);
    assert_eq!(
        world.member_reads(&shown).await[0]["link_previews_removed"],
        true
    );
    let more = json!({"flags": 4, "content": "mine now"});
    world.refused(("PATCH", &path), more, 403, 50005).await;
}

#[tokio::test]
async fn no_channel_is_one_to_publish_from() {
    let world = World::start("crosspost").await;
    let sent = world.say(json!({"content": "news"})).await;
    let id = sent["id"].as_str().unwrap();
    let channel = format!("/channels/{}/messages", world.general);
    let path = format!("{channel}/{id}/crosspost");
    world
        .refused(("POST", &path), Value::Null, 400, 50024)
        .await;
    let nowhere = format!("{channel}/175928847299117063/crosspost");
    world
        .refused(("POST", &nowhere), Value::Null, 404, 10008)
        .await;
}

#[tokio::test]
async fn hiding_links_needs_the_right_to_manage_messages() {
    let rights = PLAIN & !Permissions::MANAGE_MESSAGES.bits();
    let world = World::with("suppress-right", rights).await;
    let token = &world.app.member.token;
    let said = world.person_says(token, "see https://example.org").await;
    let id = number(said["id"].as_str().unwrap());
    let path = format!("/channels/{}/messages/{id}", world.general);
    world
        .refused(("PATCH", &path), json!({"flags": 4}), 403, 50013)
        .await;
}

#[tokio::test]
async fn hiding_the_embeds_of_its_own_message_takes_them_off() {
    let world = World::start("suppress-own").await;
    let sent = world
        .say(json!({"content": "card", "embeds": [{"title": "Card"}]}))
        .await;
    let id = sent["id"].as_str().unwrap();
    let path = format!("/channels/{}/messages/{id}", world.general);
    let hidden = world.ok("PATCH", &path, json!({"flags": 4})).await;
    assert_eq!(
        (&hidden["flags"], &hidden["embeds"]),
        (&json!(4), &json!([]))
    );

    let quiet = world
        .say(json!({"content": "https://example.org", "flags": 4}))
        .await;
    assert_eq!(quiet["flags"], 4);
}
