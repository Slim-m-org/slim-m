// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Bots told of one event share its reads, and still each get their own.

use axum::body::Body;
use axum::http::Request;
use serde_json::{Value, json};

use super::files::{form, posted};
use super::hidden::hide;
use super::socket::{EVERYTHING, Live, listen};
use super::support::app::TestApp;
use super::world::{PLAIN, World, make_bot, number};

/// Two bots, both connected.
async fn pair(name: &str, permissions: i64) -> (World, [(Live, String); 2]) {
    let world = World::with(name, permissions).await;
    let (token, second) = make_bot(&world.app, "second", permissions).await;
    let first = Live::start(&world, EVERYTHING).await;
    let mut other = Live::open(listen(&world).await, "").await;
    other.identify(&token, EVERYTHING).await;
    other.next("GUILD_CREATE").await;
    let bots = [(first, world.bot_uuid.clone()), (other, second)];
    (world, bots)
}

/// The file's address, once it was seen to be `reader`'s own and to work.
async fn own_link(world: &World, file: &Value, reader: &str) -> String {
    let url = file["url"].as_str().unwrap();
    assert_eq!(file["proxy_url"], url);
    let local = &url[url.find("/cdn/").unwrap()..];
    let mine = format!("is={}&", reader.replace('-', ""));
    assert!(local.contains(&mine), "{local} is not for {reader}");
    let request = Request::get(local).body(Body::empty()).unwrap();
    assert_eq!(world.raw(request).await.status, 200);
    url.to_owned()
}

#[tokio::test]
async fn each_bot_gets_its_own_file_links_and_mentions() {
    let (world, mut bots) = pair("shared-links", PLAIN).await;
    let file = [("files[0]", "a.png", "one")];
    let embed = json!({"embeds": [{"title": "t", "image": {"url": "attachment://a.png"}}]});
    let first = form(&embed.to_string(), &file);
    let first = world.raw(posted(&world, Body::from(first))).await;
    assert_eq!(first.status, 200, "{}", first.body);
    let ping = json!({
        "content": "<@BOT> see".replace("BOT", &number(&bots[1].1)),
        "message_reference": {"message_id": first.body["id"]},
        "allowed_mentions": {"parse": ["users"], "replied_user": false},
    });
    let second = form(&ping.to_string(), &file);
    let second = world.raw(posted(&world, Body::from(second))).await;
    assert_eq!(second.status, 200, "{}", second.body);

    for (live, bot) in &mut bots {
        let shown = live.next("MESSAGE_CREATE").await;
        let url = own_link(&world, &shown["attachments"][0], bot).await;
        assert_eq!(shown["embeds"][0]["image"]["url"], json!(url));
        assert_eq!(shown["member"]["user"], Value::Null);
        let reply = live.next("MESSAGE_CREATE").await;
        own_link(&world, &reply["attachments"][0], bot).await;
        let parent = &reply["referenced_message"];
        let url = own_link(&world, &parent["attachments"][0], bot).await;
        assert_eq!(parent["embeds"][0]["image"]["url"], json!(url));
        let mentioned = reply["mentions"].as_array().unwrap();
        assert_eq!(mentioned.len(), 1, "{mentioned:?}");
        assert_eq!(mentioned[0]["username"], "second");
    }
}

#[tokio::test]
async fn each_bot_gets_its_own_file_links_in_a_layout() {
    let (world, mut bots) = pair("shared-layout", PLAIN).await;
    let media = json!({"url": "attachment://a.png"});
    let layout = json!({"flags": 1 << 15, "components": [{"type": 17, "components": [
        {"type": 12, "items": [{"media": media}]},
        {"type": 13, "file": media},
    ]}]});
    let files = [("files[0]", "a.png", "one"), ("files[1]", "b.txt", "two")];
    let body = form(&layout.to_string(), &files);
    let sent = world.raw(posted(&world, Body::from(body))).await;
    assert_eq!(sent.status, 200, "{}", sent.body);
    for (live, bot) in &mut bots {
        let shown = live.next("MESSAGE_CREATE").await;
        let inside = &shown["components"][0]["components"];
        for media in [&inside[0]["items"][0]["media"], &inside[1]["file"]] {
            own_link(&world, media, bot).await;
        }
        let beside = &shown["attachments"][0];
        assert_eq!(
            beside["filename"], "b.txt",
            "the one the layout does not show"
        );
        own_link(&world, beside, bot).await;
        assert_eq!(inside[1]["name"], "a.png");
    }
}

#[tokio::test]
async fn each_bot_sees_which_reaction_is_its_own() {
    let (world, mut bots) = pair("shared-reactions", PLAIN).await;
    let sent = world.say(json!({"content": "react"})).await;
    let place = format!(
        "/channels/{}/messages/{}",
        world.general,
        sent["id"].as_str().unwrap()
    );
    let react = format!("{place}/reactions/%F0%9F%91%8D/@me");
    world.ok("PUT", &react, Value::Null).await;
    world.ok("PATCH", &place, json!({"content": "again"})).await;
    for (live, bot) in &mut bots {
        let changed = live.next("MESSAGE_UPDATE").await;
        let own = *bot == world.bot_uuid;
        let shown = &changed["reactions"][0];
        assert_eq!((&shown["count"], &shown["me"]), (&json!(1), &json!(own)));
        assert_eq!(changed["content"], "again");
    }
}

#[tokio::test]
async fn each_bot_hears_only_of_the_channels_it_sees() {
    let (world, [(mut first, _), (mut second, second_id)]) = pair("shared-places", 0).await;
    let id = world.app.create_channel("staff").await;
    first.next("CHANNEL_CREATE").await;
    second.next("CHANNEL_CREATE").await;
    hide(&world, &id).await;
    let gone = first.next("CHANNEL_DELETE").await;
    assert_eq!(gone["id"], json!(number(&id)));
    second.next("CHANNEL_DELETE").await;

    let admin = &world.app.admin.token;
    let view = slimm_server::permissions::Permissions::VIEW_CHANNEL.bits();
    let let_in = format!("/channels/{id}/overwrites/member/{second_id}");
    let body = json!({"allow": view, "deny": 0});
    world.native(admin, "PUT", &let_in, body).await;
    assert_eq!(second.next("CHANNEL_CREATE").await["name"], "staff");
    let rename = format!("/channels/{id}");
    let body = json!({"name": "crew"});
    world.native(admin, "PATCH", &rename, body).await;
    assert_eq!(second.next("CHANNEL_UPDATE").await["name"], "crew");
    let heard = first.until_quiet().await;
    assert!(!heard.iter().any(|name| name.starts_with("CHANNEL")));
}

#[tokio::test]
async fn a_bot_that_connects_later_gets_the_channels_as_they_are() {
    let app = TestApp::start("discord-shared-late").await;
    let world = World::in_app(app, PLAIN).await;
    drop(Live::start(&world, EVERYTHING).await);
    let id = world.app.create_channel("late").await;
    let mut live = Live::open(listen(&world).await, "").await;
    live.identify(&world.bot, EVERYTHING).await;
    let opening = live.next("GUILD_CREATE").await;
    let known = opening["channels"].as_array().unwrap();
    assert!(known.iter().any(|one| one["id"] == json!(number(&id))));
}

#[tokio::test]
async fn a_bot_that_blocks_somebody_reads_for_itself() {
    let (world, mut bots) = pair("shared-blocks", PLAIN).await;
    let (_, blocker) = &bots[0];
    let member = world.app.member.id;
    let blocker_id = slimm_server::ids::UserId(blocker.parse().unwrap());
    world
        .app
        .store
        .block_user(blocker_id, member)
        .await
        .unwrap();
    let sent = world.say(json!({"content": "react"})).await;
    let id = sent["id"].as_str().unwrap().to_owned();
    let uuid = world
        .member_reads(&format!("/channels/{}/messages", world.general_uuid))
        .await;
    let uuid = uuid[0]["id"].as_str().unwrap().to_owned();
    let react = format!("/messages/{uuid}/reactions/%F0%9F%91%8D");
    let token = &world.app.member.token;
    world.native(token, "PUT", &react, Value::Null).await;
    let place = format!("/channels/{}/messages/{id}", world.general);
    world.ok("PATCH", &place, json!({"content": "again"})).await;
    for ((live, _), count) in bots.iter_mut().zip([0, 1]) {
        let changed = live.next("MESSAGE_UPDATE").await;
        assert_eq!(changed["reactions"].as_array().map_or(0, Vec::len), count);
    }
}
