// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's token in the shape of a Discord one, for the bots and libraries that look inside.

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use serde_json::{Value, json};

use super::socket::{Live, listen};
use super::support::app::{TestApp, call};
use super::world::{PLAIN, World};

async fn new_token(world: &World, method: &str, path: &str, body: Value) -> Value {
    world
        .native(&world.app.admin.token, method, path, body)
        .await
}

fn shaped(made: &Value) -> String {
    made["discord_token"].as_str().unwrap().to_owned()
}

/// What `atob(token.split(".")[0])` gives a bot.
fn named(token: &str) -> String {
    let number = token.split('.').next().unwrap();
    let padded = format!("{number}{}", "=".repeat((4 - number.len() % 4) % 4));
    String::from_utf8(STANDARD.decode(padded).unwrap()).unwrap()
}

async fn status(world: &World, token: &str) -> u16 {
    let reply = world.call_as(token, "GET", "/users/@me", Value::Null);
    reply.await.status.as_u16()
}

#[tokio::test]
async fn a_token_of_discords_shape_names_the_bot_and_lets_it_in() {
    let world = World::start("shape").await;
    let body = json!({"username": "ported", "permissions": PLAIN});
    let made = new_token(&world, "POST", "/bots", body).await;
    let token = shaped(&made);
    let own = world
        .call_as(&token, "GET", "/users/@me", Value::Null)
        .await;
    assert_eq!(own.body["id"], json!(named(&token)));
    assert_eq!(own.body["username"], "ported");
    let lengths: Vec<_> = token.split('.').map(str::len).collect();
    assert_eq!(lengths, [26, 6, 38], "as Discord's are");

    let mut live = Live::open(listen(&world).await, "").await;
    live.identify(&token, 1).await;
    assert_eq!(live.ready["user"]["username"], "ported");
    assert_eq!(status(&world, made["token"].as_str().unwrap()).await, 200);
}

#[tokio::test]
async fn a_secret_under_another_bots_number_opens_nothing() {
    let world = World::start("shape-wrong").await;
    let body = |name: &str| json!({"username": name, "permissions": PLAIN});
    let one = shaped(&new_token(&world, "POST", "/bots", body("one")).await);
    let two = shaped(&new_token(&world, "POST", "/bots", body("two")).await);
    let (number, _) = one.split_once('.').unwrap();
    let (_, secret) = two.split_once('.').unwrap();
    let unknown = STANDARD.encode("1585117054505170586");
    for wrong in [format!("{number}.{secret}"), format!("{unknown}.{secret}")] {
        assert_eq!(status(&world, &wrong).await, 401);
        let mut live = Live::open(listen(&world).await, "").await;
        let who = json!({"token": wrong, "intents": 0, "properties": {}});
        live.send(json!({"op": 2, "d": who})).await;
        while live.frame().await.is_some() {}
        assert_eq!(live.closed, Some(4004));
    }
    assert_eq!(status(&world, &two).await, 200);
}

#[tokio::test]
async fn a_new_token_comes_in_both_shapes_and_ends_the_old_ones() {
    let world = World::start("shape-again").await;
    let body = json!({"username": "ported", "permissions": PLAIN});
    let made = new_token(&world, "POST", "/bots", body).await;
    let path = format!("/bots/{}/token", made["bot"]["user_id"].as_str().unwrap());
    let again = new_token(&world, "POST", &path, Value::Null).await;
    assert_eq!(status(&world, &shaped(&made)).await, 401);
    assert_eq!(status(&world, &shaped(&again)).await, 200);
    assert_eq!(named(&shaped(&made)), named(&shaped(&again)));
}

#[tokio::test]
async fn the_native_api_takes_its_own_shape_only() {
    let app = TestApp::start("discord-shape-native").await;
    let world = World::in_app(app, PLAIN).await;
    let body = json!({"username": "ported", "permissions": PLAIN});
    let made = new_token(&world, "POST", "/bots", body).await;
    for (token, wanted) in [
        (shaped(&made), 401),
        (made["token"].as_str().unwrap().to_owned(), 200),
    ] {
        let (status, _) = call(&world.app.router, "GET", "/me", Some(&token), None).await;
        assert_eq!(status.as_u16(), wanted);
    }
}
