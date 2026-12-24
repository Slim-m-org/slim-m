// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Posting through a webhook, and changing what was posted through it.

use axum::body::Body;
use axum::http::Request;
use serde_json::{Value, json};
use uuid::Uuid;

use super::channel_edit::{KEEPER, at};
use super::description::judge;
use super::files::form;
use super::hidden::hide;
use super::socket::{EVERYTHING, Live};
use super::webhooks::{MANAGES, address, make, native_webhook};
use super::world::{PLAIN, World, make_bot, number};
use slimm_server::permissions::Permissions;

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

/// Discord takes longer names, and characters that people are not shown here.
#[tokio::test]
async fn both_kinds_of_webhook_take_the_same_names() {
    let world = World::with("post-names", MANAGES).await;
    let (id, token) = native_webhook(&world).await;
    let hook = make(&world, "Bridge").await;
    let messages = format!("/channels/{}/messages", world.general_uuid);
    for path in [format!("/webhooks/{id}/{token}"), address(&hook)] {
        for (sent, shown) in [
            ("x".repeat(70), "x".repeat(64)),
            ("M\u{200d}ia".to_owned(), "Mia".to_owned()),
        ] {
            let body = json!({"content": "x", "username": sent});
            let reply = world.bare("POST", &path, body).await;
            assert_eq!(reply.status, 204, "{}", reply.body);
            let read = world.member_reads(&messages).await;
            assert_eq!(read[0]["webhook_username"], shown);
        }
        let body = json!({"content": "x", "username": "x".repeat(81)});
        let reply = world.bare("POST", &path, body).await;
        assert!(
            reply.body["errors"]["username"].is_object(),
            "{}",
            reply.body
        );
        let body = json!({"content": "x", "username": " "});
        assert_eq!(world.bare("POST", &path, body).await.status, 204);
    }
}

#[tokio::test]
async fn a_name_that_was_moderated_is_not_given_back() {
    let world = World::with("post-moderated", MANAGES).await;
    let hook = make(&world, "Bridge").await;
    let sent = post(&world, &hook, json!({"content": "x", "username": "Rude"})).await;
    // What a moderation module leaves behind.
    sqlx::query("UPDATE webhook_message_usernames SET username = 'masked'")
        .execute(&world.app.pool)
        .await
        .unwrap();
    let path = format!("{}/messages/{}", address(&hook), text(&sent["id"]));
    let read = world.bare("GET", &path, Value::Null).await;
    assert_eq!(read.body["author"]["username"], "masked");
}

#[tokio::test]
async fn a_title_makes_a_forum_post_of_what_a_webhook_says() {
    let world = World::with("post-forum", KEEPER | MANAGES).await;
    let forum = json!({"name": "help", "type": 15});
    let forum = world.make_channel(forum).await;
    let hooks = format!("{}/webhooks", at(&forum));
    let hook = world.ok("POST", &hooks, json!({"name": "Bridge"})).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let body = json!({"content": "Since today", "username": "Mia", "thread_name": "It is broken"});
    let sent = post(&world, &hook, body).await;
    assert_eq!(
        (&sent["content"], &sent["id"]),
        (&json!("Since today"), &sent["channel_id"])
    );
    let thread = live.next("THREAD_CREATE").await;
    assert_eq!(
        (&thread["id"], &thread["name"], &thread["parent_id"]),
        (&sent["channel_id"], &json!("It is broken"), &forum["id"])
    );

    let here = text(&thread["id"]);
    let first = format!("{}/messages/{here}?thread_id={here}", address(&hook));
    let changed = world
        .bare("PATCH", &first, json!({"content": "Since noon"}))
        .await;
    assert_eq!(changed.status, 200, "{}", changed.body);
    assert_eq!(changed.body["channel_id"], here);
    let read = world.bare("GET", &first, Value::Null).await;
    assert_eq!(
        (&read.body["content"], &read.body["channel_id"]),
        (&json!("Since noon"), &json!(here))
    );
    let more = format!("{}?wait=true&thread_id={here}", address(&hook));
    let more = world
        .bare("POST", &more, json!({"content": "And more"}))
        .await;
    assert_eq!(more.body["channel_id"], here, "{}", more.body);

    live.until_quiet().await;
    let again = json!({"content": "Again", "thread_name": "Two"});
    post(&world, &hook, again).await;
    let heard = live.until_quiet().await;
    for event in ["MESSAGE_CREATE", "THREAD_CREATE"] {
        let times = heard.iter().filter(|name| *name == event).count();
        assert_eq!(times, 1, "{event} in {heard:?}");
    }

    let in_thread = format!("{}?thread_id={here}", address(&hook));
    for (path, body, code) in [
        (address(&hook), json!({"content": "x"}), 220_001),
        (
            in_thread,
            json!({"content": "x", "thread_name": "y"}),
            220_002,
        ),
        (
            address(&hook),
            json!({"content": "x", "thread_name": " "}),
            50035,
        ),
        (address(&hook), json!({"thread_name": "y"}), 50006),
    ] {
        let reply = world.bare("POST", &path, body).await;
        let said = (reply.status.as_u16(), &reply.body["code"]);
        assert_eq!(said, (400, &json!(code)), "{path}");
    }
}

/// The token may be in other hands than the bot's, so it lets nobody in.
#[tokio::test]
async fn a_post_goes_into_a_private_thread_the_bot_sees_and_brings_nobody() {
    let world = World::with("post-private", KEEPER | MANAGES).await;
    let hook = make(&world, "Bridge").await;
    let threads = format!("/channels/{}/threads", world.general);
    let thread = world
        .ok("POST", &threads, json!({"name": "Ticket", "type": 12}))
        .await;
    let into = format!(
        "{}?wait=true&thread_id={}",
        address(&hook),
        text(&thread["id"])
    );
    let hello = format!("hello <@{}>", world.member_number());
    let sent = world.bare("POST", &into, json!({"content": hello})).await;
    assert_eq!(sent.status, 200, "{}", sent.body);
    assert_eq!(sent.body["channel_id"], thread["id"]);
    let people = format!("{}/thread-members", at(&thread));
    let within = async || world.get(&people).await.as_array().unwrap().len();
    assert_eq!(within().await, 1);
    let messages = format!("{}/messages", at(&thread));
    world.ok("POST", &messages, json!({"content": hello})).await;
    assert_eq!(within().await, 2, "the bot itself does bring them");

    let elsewhere = world
        .make_channel(json!({"name": "other", "type": 0}))
        .await;
    let other = format!("{}/webhooks", at(&elsewhere));
    let other = world.ok("POST", &other, json!({"name": "Other"})).await;
    let into = format!("{}?thread_id={}", address(&other), text(&thread["id"]));
    let reply = world.bare("POST", &into, json!({"content": "x"})).await;
    assert_eq!(
        (reply.status.as_u16(), &reply.body["code"]),
        (404, &json!(10003))
    );
}

/// To the holder of a token, a private thread its bot is not in is none.
#[tokio::test]
async fn a_post_does_not_find_a_private_thread_its_bot_does_not_see() {
    let world = World::with("post-unseen", PLAIN | Permissions::MANAGE_SERVER.bits()).await;
    let hook = make(&world, "Bridge").await;
    let (keeper, _) = make_bot(&world.app, "keeper", KEEPER).await;
    let threads = format!("/channels/{}/threads", world.general);
    let asked = json!({"name": "Ticket", "type": 12});
    let thread = world.call_as(&keeper, "POST", &threads, asked).await.body;
    let mut said = Vec::new();
    for thread in [text(&thread["id"]), "175928847299117063"] {
        let into = format!("{}?thread_id={thread}", address(&hook));
        let reply = world.bare("POST", &into, json!({"content": "x"})).await;
        said.push((reply.status.as_u16(), reply.body));
    }
    assert_eq!((said[0].0, &said[0].1["code"]), (404, &json!(10003)));
    assert_eq!(said[0], said[1]);
}

#[tokio::test]
async fn a_thread_has_no_webhooks_of_its_own() {
    let world = World::with("hooks-thread", KEEPER | MANAGES).await;
    let (_, public) = world.thread_on_message("one").await;
    let threads = format!("/channels/{}/threads", world.general);
    let private = world
        .ok("POST", &threads, json!({"name": "Ticket", "type": 12}))
        .await;
    for thread in [&public, &private] {
        let path = format!("{}/webhooks", at(thread));
        world
            .refused(("POST", &path), json!({"name": "x"}), 400, 50024)
            .await;
    }
    let body = json!({"channel_id": world.native_of(&private).await, "label": "x"});
    let admin = &world.app.admin.token;
    let (status, _) = world.app.call("POST", "/webhooks", admin, Some(body)).await;
    assert_eq!(status.as_u16(), 400);
}
