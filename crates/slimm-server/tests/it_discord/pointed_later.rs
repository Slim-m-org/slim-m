// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A picture of this server in an embed after it was changed, removed or its owner left, and who
//! may name one.

use serde_json::{Value, json};

use super::emoji::still;
use super::guild::PICTURE;
use super::interactions::stage_in;
use super::pointed_pictures::{CDN, load, shown, world};
use super::support::ws::read_frame_of_type;
use super::world::World;

/// The bot's own avatar or banner, changed, and its address.
async fn change(world: &World, what: &str) -> String {
    let me = json!({what: PICTURE});
    let me = world.ok("PATCH", "/users/@me", me).await;
    let hash = me[what].as_str().unwrap();
    format!("{CDN}/{what}s/{}/{hash}.png", world.bot_id)
}

fn picture(address: &str) -> Value {
    json!({"embeds": [{"title": "t", "image": {"url": address}}]})
}

async fn token(world: &World) -> Value {
    shown(world).await[0]["image_token"].clone()
}

async fn status(world: &World, token: &Value) -> u16 {
    load(world, token.as_str().unwrap()).await.0
}

/// Apps show the picture they kept under a token without asking.
#[tokio::test]
async fn a_changed_picture_has_another_token_and_a_removed_one_none() {
    let world = world("later-token", false).await;
    let here = format!("/guilds/{}", world.guild);
    for (what, of_server) in [("avatar", false), ("banner", false), ("icon", true)] {
        let set = |to: Value| {
            let path = if of_server { &here } else { "/users/@me" };
            world.ok("PATCH", path, json!({what: to}))
        };
        let owner = if of_server {
            &world.guild
        } else {
            &world.bot_id
        };
        let now = set(PICTURE.into()).await;
        let hash = now[what].as_str().unwrap();
        world
            .say(picture(&format!("{CDN}/{what}s/{owner}/{hash}.png")))
            .await;
        let first = token(&world).await;
        assert_eq!(token(&world).await, first, "{what}: the same until then");
        assert_eq!(status(&world, &first).await, 200, "{what}");

        set(PICTURE.into()).await;
        let second = token(&world).await;
        assert!(second.is_string() && second != first, "{what}");
        assert_eq!(status(&world, &second).await, 200, "{what}");
        assert_eq!(status(&world, &first).await, 404, "{what}: not the new one");

        set(Value::Null).await;
        assert_eq!(token(&world).await, Value::Null, "{what}");
        assert_eq!(status(&world, &second).await, 404, "{what}");
    }
}

#[tokio::test]
async fn a_layout_shows_the_picture_there_is_now() {
    let world = world("later-layout", false).await;
    let media = json!({"url": change(&world, "avatar").await});
    let gallery = json!({"type": 12, "items": [{"media": media}]});
    let frame = json!({"type": 17, "components": [gallery]});
    let sent = json!({"flags": 1 << 15, "components": [frame]});
    world.say(sent).await;
    let path = format!("/channels/{}/messages?limit=1", world.general_uuid);
    let token = async || {
        let message = world.member_reads(&path).await[0].clone();
        message["layout"][0]["pieces"][0]["items"][0]["image_token"].clone()
    };
    let first = token().await;
    assert_eq!(status(&world, &first).await, 200);
    change(&world, "avatar").await;
    let second = token().await;
    assert!(second.is_string() && second != first, "{second}");
    assert_eq!(status(&world, &second).await, 200);
    let none = json!({"avatar": Value::Null});
    world.ok("PATCH", "/users/@me", none).await;
    assert_eq!(token().await, Value::Null);
}

#[tokio::test]
async fn a_deleted_emoji_or_account_leaves_no_token() {
    let world = world("later-gone", false).await;
    let shelf = format!("/guilds/{}/emojis", world.guild);
    let emoji = world.ok("POST", &shelf, still("teahouse")).await;
    let emoji = emoji["id"].as_str().unwrap();
    world
        .say(picture(&format!("{CDN}/emojis/{emoji}.png")))
        .await;
    assert!(token(&world).await.is_string());
    world
        .call("DELETE", &format!("{shelf}/{emoji}"), Value::Null)
        .await;
    assert_eq!(token(&world).await, Value::Null);

    let (store, member) = (&world.app.store, world.app.member.id);
    store.set_avatar_updated(member).await.unwrap();
    let number = world.member_number();
    let hash = world.get(&format!("/users/{number}")).await["avatar"].clone();
    let address = format!("{CDN}/avatars/{number}/{}.png", hash.as_str().unwrap());
    world.say(picture(&address)).await;
    assert!(token(&world).await.is_string());
    store.delete_account(member).await.unwrap();
    let path = format!("/channels/{}/messages?limit=1", world.general_uuid);
    let left = &world.app.admin.token;
    let left = world.native(left, "GET", &path, Value::Null).await;
    assert_eq!(left[0]["embeds"][0]["image_token"], Value::Null, "{left}");
    assert_eq!(left[0]["embeds"][0]["title"], "t");
}

#[tokio::test]
async fn an_address_that_is_sent_back_after_a_change_keeps_the_picture() {
    let world = world("later-edit", false).await;
    let address = change(&world, "avatar").await;
    let sent = world.say(picture(&address)).await;
    let media = json!({"type": 12, "items": [{"media": {"url": address}}]});
    let layout = world
        .say(json!({"flags": 1 << 15, "components": [media]}))
        .await;
    change(&world, "avatar").await;
    let path = |sent: &Value| {
        let id = sent["id"].as_str().unwrap();
        format!("/channels/{}/messages/{id}", world.general)
    };

    let mut layout = world.get(&path(&layout)).await;
    let back = json!({"flags": 1 << 15, "components": layout["components"].take()});
    world.ok("PATCH", &path(&layout), back).await;
    assert_eq!(status(&world, &token(&world).await).await, 200, "a layout");
    world.call("DELETE", &path(&layout), Value::Null).await;

    // More than once, since each edit has to remember for the next.
    for title in ["closed", "open", "closed again"] {
        let mut embed = world.get(&path(&sent)).await["embeds"][0].clone();
        assert_eq!(embed["image"]["url"], json!(address));
        embed["title"] = json!(title);
        let edited = json!({"embeds": [embed]});
        world.ok("PATCH", &path(&sent), edited).await;
        assert_eq!(shown(&world).await[0]["title"], title);
        assert_eq!(status(&world, &token(&world).await).await, 200, "{title}");
    }
    // Another message never had it, so there it is an address outside, and previews are off.
    world.say(picture(&address)).await;
    assert_eq!(token(&world).await, Value::Null);
}

#[tokio::test]
async fn the_same_goes_for_an_answer_only_one_person_sees() {
    let world = world("later-private", false).await;
    let mut stage = stage_in(world, json!({"name": "a", "description": "x"})).await;
    let mut client = stage.client().await;
    let asked = stage.run(json!([]), None).await;
    let address = change(&stage.world, "avatar").await;
    let mut data = picture(&address);
    data["flags"] = json!(64);
    stage.answer(&asked, json!({"type": 4, "data": data})).await;
    read_frame_of_type(&mut client, "message.ephemeral").await;
    change(&stage.world, "avatar").await;
    let original = format!("{}/messages/@original", stage.webhook(&asked));
    for body in [picture(&address), json!({"content": "more"})] {
        stage.world.ok("PATCH", &original, body).await;
        let frame = read_frame_of_type(&mut client, "message.ephemeral").await;
        let token = &frame["message"]["embeds"][0]["image_token"];
        assert_eq!(status(&stage.world, token).await, 200, "{frame}");
    }
}

/// Only the server itself names its pictures so, after it checked that the bot knew them.
#[tokio::test]
async fn a_picture_is_taken_by_name_from_nobody_outside() {
    let world = world("later-names", true).await;
    change(&world, "avatar").await;
    let named =
        |url: &str| json!([{"title": "t", "image": {"url": url}, "thumbnail": {"url": url}}]);
    let ours = [
        format!("slimm-picture:avatar/{}/0", world.bot_uuid),
        "slimm-picture:stand-in/1".to_owned(),
    ];
    let path = format!("/channels/{}/messages", world.general_uuid);
    let hook = json!({"channel_id": world.general_uuid, "label": "Grafana"});
    let admin = &world.app.admin.token;
    let hook = world.native(admin, "POST", "/webhooks", hook).await;
    let hook = hook["delivery_path"].as_str().unwrap();
    for name in ours {
        let id = uuid::Uuid::now_v7();
        let pictures = json!([{"type": "gallery", "items": [{"url": name}]}]);
        let body = json!({"id": id, "content": "", "layout": pictures});
        let request = axum::http::Request::post(&path)
            .header("authorization", format!("Bearer {}", world.bot))
            .header("content-type", "application/json")
            .body(axum::body::Body::from(body.to_string()));
        assert_eq!(world.raw(request.unwrap()).await.status, 400, "a layout");
        let body = json!({"id": id, "content": "x", "embeds": named(&name)});
        let sent = world.native(&world.bot, "POST", &path, body).await;
        assert_eq!(sent["embeds"][0]["image_token"], Value::Null, "{sent}");
        let body = json!({"content": "y", "embeds": named(&name)});
        let one = format!("{path}/{id}");
        let sent = world.native(&world.bot, "PATCH", &one, body).await;
        assert_eq!(sent["embeds"][0]["thumbnail_token"], Value::Null, "{sent}");
        let said = world
            .person_says(&world.app.member.token, "@helper hi")
            .await;
        let body = json!({"in_reply_to_id": said["id"], "content": "x", "embeds": named(&name)});
        let quiet = format!("/channels/{}/ephemeral-messages", world.general_uuid);
        let sent = world.native(&world.bot, "POST", &quiet, body).await;
        assert_eq!(sent["embeds"][0]["image_token"], Value::Null, "{sent}");
        let one = format!("{quiet}/{}", sent["id"].as_str().unwrap());
        let body = json!({"content": "x", "embeds": named(&name)});
        let sent = world.native(&world.bot, "PUT", &one, body).await;
        assert_eq!(sent["embeds"][0]["image_token"], Value::Null, "{sent}");
        world
            .native("", "POST", hook, json!({"embeds": named(&name)}))
            .await;
        let embeds = shown(&world).await;
        assert_eq!(
            (&embeds[0]["title"], &embeds[0]["image_token"]),
            (&json!("t"), &Value::Null)
        );
    }
}
