// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The picture of a bot's webhook and of one post through it.

use axum::http::Request;
use serde_json::{Value, json};

use super::guild::PICTURE;
use super::pointed_pictures::{CDN, load, world};
use super::webhooks::{address, make, native_webhook};
use super::world::World;

async fn post(world: &World, address: &str, body: Value) -> Value {
    let path = format!("{address}?wait=true");
    let reply = world.bare("POST", &path, body).await;
    assert_eq!(reply.status, 200, "{}", reply.body);
    reply.body
}

/// The newest message as a member's app gets it.
async fn newest(world: &World) -> Value {
    let path = format!("/channels/{}/messages?limit=1", world.general_uuid);
    world.member_reads(&path).await[0].clone()
}

async fn status_at_cdn(world: &World, owner: &Value, hash: &Value) -> u16 {
    let (owner, hash) = (owner.as_str().unwrap(), hash.as_str().unwrap());
    let asked = Request::get(format!("/cdn/avatars/{owner}/{hash}.png"));
    let asked = asked.body(axum::body::Body::empty()).unwrap();
    world.raw(asked).await.status.as_u16()
}

#[tokio::test]
async fn a_webhooks_own_picture_is_on_its_posts() {
    let world = world("hook-own-picture", false).await;
    let path = format!("/channels/{}/webhooks", world.general);
    let asked = json!({"name": "Bridge", "avatar": PICTURE});
    let hook = world.ok("POST", &path, asked).await;
    assert!(hook["avatar"].is_string(), "{hook}");
    assert_eq!(
        status_at_cdn(&world, &hook["id"], &hook["avatar"]).await,
        200
    );
    let seen = world.bare("GET", &address(&hook), Value::Null).await;
    assert_eq!(seen.body["avatar"], hook["avatar"]);

    let sent = post(&world, &address(&hook), json!({"content": "x"})).await;
    assert_eq!(sent["author"]["avatar"], hook["avatar"]);
    let shown = newest(&world).await;
    let token = shown["webhook_avatar_token"].as_str().unwrap();
    assert_eq!(load(&world, token).await.0, 200);

    let gone = json!({"avatar": null});
    let gone = world.bare("PATCH", &address(&hook), gone).await;
    assert_eq!(
        (gone.status.as_u16(), &gone.body["avatar"]),
        (200, &Value::Null)
    );
    let sent = post(&world, &address(&hook), json!({"content": "y"})).await;
    assert_eq!(sent["author"]["avatar"], Value::Null);
    assert!(newest(&world).await["webhook_avatar_token"].is_null());
}

#[tokio::test]
async fn a_post_with_a_persons_name_and_picture_stays_the_bots() {
    let world = world("hook-picture-of", false).await;
    let hook = make(&world, "Bridge").await;
    let me = world
        .ok("PATCH", "/users/@me", json!({"avatar": PICTURE}))
        .await;
    let theirs = me["avatar"].as_str().unwrap();
    let theirs = format!("{CDN}/avatars/{}/{theirs}.webp?size=1024", world.bot_id);
    let name = "member";
    let body = json!({"content": "x", "username": name, "avatar_url": theirs});
    let sent = post(&world, &address(&hook), body).await;
    assert_eq!(sent["author"]["bot"], true);
    assert_eq!(
        sent["author"]["avatar"],
        Value::Null,
        "none below its number"
    );
    let shown = newest(&world).await;
    assert_eq!(shown["author_id"], world.bot_uuid.as_str());
    assert_eq!(shown["webhook_username"], name);
    let token = shown["webhook_avatar_token"].as_str().unwrap();
    assert_eq!(load(&world, token).await.0, 200);
}

#[tokio::test]
async fn a_webhook_with_a_refused_picture_is_not_made() {
    let world = world("hook-picture-refused", false).await;
    let path = format!("/channels/{}/webhooks", world.general);
    let text = "data:image/png;base64,aGk=";
    for wrong in ["https://example.org/a.png", text] {
        let asked = json!({"name": "Bridge", "avatar": wrong});
        let reply = world.call("POST", &path, asked).await;
        assert_eq!(reply.status, 400, "{wrong}: {}", reply.body);
    }
    assert_eq!(world.get(&path).await, json!([]));
}

#[tokio::test]
async fn a_persons_webhook_takes_an_outside_picture_for_a_post() {
    let world = world("hook-picture-plain", true).await;
    let (id, token) = native_webhook(&world).await;
    let path = format!("/webhooks/{id}/{token}");
    let body = json!({"content": "x", "avatar_url": "https://example.org/a.png"});
    post(&world, &path, body).await;
    assert!(newest(&world).await["webhook_avatar_token"].is_string());
    let ours = format!("{CDN}/embed/avatars/1.png");
    let body = json!({"content": "y", "avatar_url": ours});
    post(&world, &path, body).await;
    let shown = newest(&world).await;
    assert_eq!(shown["content"], "y");
    assert!(
        shown["webhook_avatar_token"].is_null(),
        "nobody is asked for it"
    );
}
