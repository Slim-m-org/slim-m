// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Posting through a webhook, and changing what was posted through it.

use axum::body::Body;
use axum::http::Request;
use serde_json::{Value, json};
use uuid::Uuid;

use super::description::judge;
use super::files::form;
use super::hidden::hide;
use super::socket::{EVERYTHING, Live};
use super::webhooks::{MANAGES, address, make, native_webhook};
use super::world::{World, number};

async fn post(world: &World, webhook: &Value, body: Value) -> Value {
    let path = format!("{}?wait=true", address(webhook));
    let reply = world.bare("POST", &path, body).await;
    assert_eq!(reply.status, 200, "{}", reply.body);
    reply.body
}

fn text(value: &Value) -> &str {
    value.as_str().unwrap()
}

#[tokio::test]
async fn a_post_shows_its_own_name_to_people_and_to_bots() {
    let world = World::with("post", MANAGES).await;
    let hook = make(&world, "Bridge").await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let body = json!({
        "content": "hello", "username": "Mia", "avatar_url": "https://example.org/a.png",
        "embeds": [{"title": "Card"}],
    });
    let sent = post(&world, &hook, body).await;
    assert_eq!(sent["webhook_id"], hook["id"]);
    assert_eq!(sent["application_id"], world.bot_id.as_str());
    let author = &sent["author"];
    assert_eq!(
        (&author["id"], &author["username"]),
        (&hook["id"], &json!("Mia"))
    );
    assert_eq!(author["bot"], true);
    assert_eq!(sent["embeds"][0]["title"], "Card");

    let heard = live.next("MESSAGE_CREATE").await;
    assert_eq!(
        (&heard["webhook_id"], &heard["author"]),
        (&hook["id"], author)
    );
    assert_eq!(heard["member"], Value::Null, "nobody in the server said it");

    let path = format!("/channels/{}/messages", world.general_uuid);
    let shown = world.member_reads(&path).await;
    assert_eq!(shown[0]["webhook_username"], "Mia");
    assert_eq!(
        shown[0]["author_id"],
        world.bot_uuid.as_str(),
        "a real author"
    );

    let plain = post(&world, &hook, json!({"content": "again"})).await;
    assert_eq!(plain["author"]["username"], "Bridge");
}

#[tokio::test]
async fn without_waiting_there_is_no_body() {
    let world = World::with("post-quiet", MANAGES).await;
    let hook = make(&world, "Bridge").await;
    let reply = world
        .bare("POST", &address(&hook), json!({"content": "hello"}))
        .await;
    assert_eq!((reply.status.as_u16(), reply.body), (204, Value::Null));
    let empty = world.bare("POST", &address(&hook), json!({})).await;
    assert_eq!(
        (empty.status.as_u16(), &empty.body["code"]),
        (400, &json!(50006))
    );
}

#[tokio::test]
async fn the_token_reads_changes_and_deletes_what_it_posted() {
    let world = World::with("post-edit", MANAGES).await;
    let hook = make(&world, "Bridge").await;
    let sent = post(&world, &hook, json!({"content": "one", "username": "Mia"})).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let path = format!("{}/messages/{}", address(&hook), text(&sent["id"]));

    let changed = world.bare("PATCH", &path, json!({"content": "two"})).await;
    assert_eq!(changed.status, 200, "{}", changed.body);
    assert_eq!(changed.body["content"], "two");
    assert_eq!(
        changed.body["author"]["username"], "Mia",
        "an edit keeps the name"
    );
    assert_eq!(live.next("MESSAGE_UPDATE").await["webhook_id"], hook["id"]);
    let read = world.bare("GET", &path, Value::Null).await;
    assert_eq!(read.body["content"], "two");
    assert_eq!(world.bare("DELETE", &path, Value::Null).await.status, 204);
    let gone = world.bare("GET", &path, Value::Null).await;
    assert_eq!(
        (gone.status.as_u16(), &gone.body["code"]),
        (404, &json!(10008))
    );
}

#[tokio::test]
async fn the_token_reaches_no_other_message() {
    let world = World::with("post-reach", MANAGES).await;
    let (hook, other) = (make(&world, "Bridge").await, make(&world, "Other").await);
    let by_bot = world.say(json!({"content": "the bot's own"})).await;
    let by_other = post(&world, &other, json!({"content": "another webhook's"})).await;
    let person = world
        .person_says(&world.app.member.token, "a person's")
        .await;
    let person = number(text(&person["id"]));
    for id in [
        text(&by_bot["id"]),
        text(&by_other["id"]),
        &person,
        "@original",
    ] {
        let path = format!("{}/messages/{id}", address(&hook));
        for (method, body) in [
            ("GET", Value::Null),
            ("PATCH", json!({"content": "x"})),
            ("DELETE", Value::Null),
        ] {
            let reply = world.bare(method, &path, body).await;
            let said = (reply.status.as_u16(), &reply.body["code"]);
            assert_eq!(said, (404, &json!(10008)), "{method} {id}");
        }
    }
    // On Discord the bot cannot change its webhook's messages either.
    let path = format!(
        "/channels/{}/messages/{}",
        world.general,
        text(&by_other["id"])
    );
    world
        .refused(("PATCH", &path), json!({"content": "x"}), 403, 50005)
        .await;
}

#[tokio::test]
async fn a_post_cannot_quote_a_message_back_to_its_holder() {
    let world = World::with("post-reply", MANAGES).await;
    let hook = make(&world, "Bridge").await;
    let person = world
        .person_says(&world.app.member.token, "in confidence")
        .await;
    let of = json!({"message_id": number(text(&person["id"]))});
    for kind in [0, 1] {
        let mut reference = of.clone();
        reference["type"] = json!(kind);
        let body = json!({"content": "see", "message_reference": reference});
        let sent = post(&world, &hook, body).await;
        assert!(!sent.to_string().contains("in confidence"), "{sent}");
    }
}

#[tokio::test]
async fn files_and_buttons_go_through_a_bots_webhook() {
    let world = World::with("post-files", MANAGES).await;
    let hook = make(&world, "Bridge").await;
    let path = format!("{}?wait=true", address(&hook));
    let button = json!({"type": 1, "components": [
        {"type": 2, "style": 1, "label": "Go", "custom_id": "go"}]});
    let payload = json!({"username": "Mia", "components": [button]}).to_string();
    let request = Request::post(format!("/api/v10{path}"))
        .header("content-type", "multipart/form-data; boundary=b")
        .body(Body::from(form(
            &payload,
            &[("files[0]", "list.txt", "one two")],
        )));
    let reply = world.raw(request.unwrap()).await;
    judge("POST", &path, reply.status, &reply.body);
    assert_eq!(reply.status, 200, "{}", reply.body);
    assert_eq!(reply.body["attachments"][0]["filename"], "list.txt");
    assert_eq!(
        reply.body["components"][0]["components"][0]["custom_id"],
        "go"
    );
}

#[tokio::test]
async fn a_post_goes_into_a_thread_of_its_channel_and_nowhere_else() {
    let world = World::with("post-thread", MANAGES).await;
    let hook = make(&world, "Bridge").await;
    let admin = &world.app.admin.token;
    let thread_in = async |channel: &str| {
        let id = Uuid::now_v7().to_string();
        let path = format!("/channels/{channel}/messages");
        let body = json!({"id": id, "content": "start"});
        world.native(admin, "POST", &path, body).await;
        let path = format!("/channels/{channel}/messages/{id}/thread");
        let thread = world.native(admin, "POST", &path, Value::Null).await;
        let thread = text(&thread["id"]).to_owned();
        let path = format!("/channels/{thread}/messages");
        let body = json!({"id": Uuid::now_v7(), "content": "first"});
        world.native(admin, "POST", &path, body).await;
        number(&id)
    };
    let here = thread_in(&world.general_uuid).await;
    let elsewhere = world.app.create_channel("other").await;
    let there = thread_in(&elsewhere).await;

    let path = format!("{}?wait=true&thread_id={here}", address(&hook));
    let sent = world.bare("POST", &path, json!({"content": "x"})).await;
    assert_eq!(sent.status, 200, "{}", sent.body);
    assert_eq!(sent.body["channel_id"], here.as_str());
    let id = text(&sent.body["id"]);
    let read = format!("{}/messages/{id}", address(&hook));
    assert_eq!(world.bare("GET", &read, Value::Null).await.status, 404);
    let read = format!("{read}?thread_id={here}");
    assert_eq!(world.bare("GET", &read, Value::Null).await.status, 200);

    for wrong in [there, number(&elsewhere)] {
        let path = format!("{}?thread_id={wrong}", address(&hook));
        let reply = world.bare("POST", &path, json!({"content": "x"})).await;
        assert_eq!(
            (reply.status.as_u16(), &reply.body["code"]),
            (404, &json!(10003))
        );
    }
    let forum = json!({"content": "x", "thread_name": "new"});
    let reply = world.bare("POST", &address(&hook), forum).await;
    assert_eq!(
        (reply.status.as_u16(), &reply.body["code"]),
        (400, &json!(220_003))
    );

    hide(&world, &world.general_uuid).await;
    let path = format!("{}?thread_id={here}", address(&hook));
    let reply = world.bare("POST", &path, json!({"content": "x"})).await;
    assert_eq!(reply.body["code"], json!(10003));
}

#[tokio::test]
async fn a_webhook_can_do_no_more_than_its_bot() {
    let world = World::with(
        "post-rights",
        slimm_server::permissions::Permissions::MANAGE_SERVER.bits(),
    )
    .await;
    let hook = make(&world, "Bridge").await;
    let sent = post(&world, &hook, json!({"content": "x"})).await;
    hide(&world, &world.general_uuid).await;
    let reply = world
        .bare("POST", &address(&hook), json!({"content": "x"}))
        .await;
    assert_eq!(reply.status, 403, "{}", reply.body);
    let path = format!("{}/messages/{}", address(&hook), text(&sent["id"]));
    assert_eq!(world.bare("GET", &path, Value::Null).await.status, 404);
}

#[tokio::test]
async fn a_webhook_a_person_made_posts_and_does_nothing_else() {
    let world = World::with("post-person", MANAGES).await;
    let (id, token) = native_webhook(&world).await;
    let path = format!("/webhooks/{id}/{token}");
    let body =
        json!({"content": "disk is full", "username": "Alert", "embeds": [{"title": "sda"}]});
    let sent = world.bare("POST", &format!("{path}?wait=true"), body).await;
    assert_eq!(sent.status, 200, "{}", sent.body);
    assert_eq!(sent.body["author"]["username"], "Alert");
    let read = format!(
        "/channels/{}/messages/{}",
        world.general,
        text(&sent.body["id"])
    );
    let read = world.get(&read).await;
    for key in ["id", "content", "webhook_id", "timestamp"] {
        assert_eq!(read[key], sent.body[key], "{key}");
    }
    assert_eq!(read["author"]["id"], id.as_str());

    let message = format!("{path}/messages/{}", text(&sent.body["id"]));
    for (method, path, body) in [
        ("GET", &message, Value::Null),
        ("PATCH", &message, json!({"content": "x"})),
        ("DELETE", &message, Value::Null),
        ("PATCH", &path, json!({"name": "x"})),
        ("DELETE", &path, Value::Null),
    ] {
        let reply = world.bare(method, path, body).await;
        let said = (reply.status.as_u16(), &reply.body["code"]);
        assert_eq!(said, (403, &json!(50013)), "{method} {path}");
    }
}
