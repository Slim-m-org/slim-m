// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Soundboard clips under Discord's name for them, and the stickers there are none of.

use std::time::Duration;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use serde_json::{Value, json};
use slimm_server::permissions::Permissions;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;

use super::hidden::hide;
use super::socket::listen;
use super::support::sounds::wav;
use super::world::{PLAIN, World};

/// As discord.py's client sees it, which gives up when the connection closes under its upload.
#[tokio::test]
async fn a_refusal_reaches_a_bot_that_is_still_sending_its_file() {
    let world = World::start("still-sending").await;
    let mut bot = TcpStream::connect(listen(&world).await).await.unwrap();
    let head = format!(
        "POST /api/v10/guilds/{}/stickers HTTP/1.1\r\nhost: a\r\nauthorization: Bot {}\r\ncontent-length: 40000\r\n\r\n",
        world.guild, world.bot
    );
    let half = [b'x'; 20_000];
    // Twice, since only a connection that stayed open takes another call.
    for _ in 0..2 {
        bot.write_all(head.as_bytes()).await.unwrap();
        bot.write_all(&half).await.unwrap();
        tokio::time::sleep(Duration::from_millis(200)).await;
        bot.write_all(&half).await.unwrap();
        let mut said = [0; 4000];
        let size = bot.read(&mut said).await.unwrap();
        let said = std::str::from_utf8(&said[..size]).unwrap();
        assert!(said.starts_with("HTTP/1.1 403"), "{said}");
    }
}

const MANAGES: i64 = PLAIN | Permissions::MANAGE_SERVER.bits();

fn asked(name: &str) -> Value {
    let sound = format!("data:audio/wav;base64,{}", STANDARD.encode(wav(1600)));
    json!({"name": name, "sound": sound, "volume": 0.5, "emoji_name": "\u{1F4EF}"})
}

fn shelf(world: &World) -> String {
    format!("/guilds/{}/soundboard-sounds", world.guild)
}

#[tokio::test]
async fn a_bot_adds_reads_changes_and_removes_a_sound() {
    let world = World::with("sounds", MANAGES).await;
    let shelf = shelf(&world);
    let made = world.call("POST", &shelf, asked("Horn")).await;
    assert_eq!(made.status.as_u16(), 201, "{}", made.body);
    let made = made.body;
    assert_eq!(
        (&made["name"], &made["emoji_name"]),
        (&json!("Horn"), &json!("\u{1F4EF}"))
    );
    assert_eq!(
        (&made["volume"], &made["emoji_id"]),
        (&json!(1.0), &Value::Null)
    );
    assert_eq!(made["user"]["id"], world.bot_id.as_str());
    let path = format!("{shelf}/{}", made["sound_id"].as_str().unwrap());
    assert_eq!(world.get(&path).await, made);
    assert_eq!(world.get(&shelf).await, json!({"items": [made]}));

    let renamed = world.ok("PATCH", &path, json!({"name": "Trumpet"})).await;
    assert_eq!(
        (&renamed["name"], &renamed["emoji_name"]),
        (&json!("Trumpet"), &made["emoji_name"])
    );
    let bare = world.ok("PATCH", &path, json!({"emoji_name": null})).await;
    assert_eq!(
        (&bare["name"], &bare["emoji_name"]),
        (&json!("Trumpet"), &Value::Null)
    );
    let taken = world
        .refused(("POST", &shelf), asked("trumpet"), 400, 50035)
        .await;
    assert!(taken["errors"]["name"].is_object(), "{taken}");

    world.ok("DELETE", &path, Value::Null).await;
    for method in ["GET", "PATCH", "DELETE"] {
        world
            .refused((method, &path), json!({"name": "x"}), 404, 10097)
            .await;
    }
}

#[tokio::test]
async fn a_bot_without_the_right_changes_no_sound_and_plays_none_from_outside_the_call() {
    let world = World::start("sounds-right").await;
    let shelf = shelf(&world);
    let upload = json!({"name": "Horn"});
    world
        .refused(("POST", &shelf), asked("Horn"), 403, 50013)
        .await;
    world.refused(("POST", &shelf), upload, 400, 50035).await;

    let (token, body) = (&world.app.admin.token, wav(1600));
    let request = axum::http::Request::post("/soundboard?name=Bell")
        .header("authorization", format!("Bearer {token}"))
        .body(body.into());
    assert!(world.raw(request.unwrap()).await.status.is_success());
    let sound = world.get(&shelf).await["items"][0].clone();
    let id = sound["sound_id"].as_str().unwrap();
    let path = format!("{shelf}/{id}");
    for (method, body) in [
        ("PATCH", json!({"name": "x"})),
        ("PATCH", json!({"volume": 0.1})),
        ("DELETE", Value::Null),
    ] {
        world.refused((method, &path), body, 403, 50013).await;
    }
    assert_eq!(world.get(&path).await, sound);
    let elsewhere = format!("/guilds/1/soundboard-sounds/{id}");
    world
        .refused(("GET", &elsewhere), Value::Null, 404, 10004)
        .await;

    let play = format!("/channels/{}/send-soundboard-sound", world.general);
    world
        .refused(("POST", &play), json!({"sound_id": id}), 400, 40032)
        .await;
    world
        .refused(("POST", &play), json!({"sound_id": "1"}), 404, 10097)
        .await;
    hide(&world, &world.general_uuid).await;
    world
        .refused(("POST", &play), json!({"sound_id": id}), 403, 50001)
        .await;
}

#[tokio::test]
async fn there_are_no_stickers_and_no_sounds_of_discords_own() {
    let world = World::with("stickers", MANAGES).await;
    let shelf = format!("/guilds/{}/stickers", world.guild);
    assert_eq!(world.get(&shelf).await, json!([]));
    assert_eq!(
        world.get("/sticker-packs").await,
        json!({"sticker_packs": []})
    );
    assert_eq!(world.get("/soundboard-default-sounds").await, json!([]));
    let form = [("file", "wave.png", "bytes")];
    let made = world
        .form(("POST", &shelf), json!({"name": "wave"}), &form)
        .await;
    assert_eq!((made.status.as_u16(), &made.body["code"]), (403, &json!(0)));
    for (method, path) in [
        ("GET", "/stickers/5".to_owned()),
        ("DELETE", format!("{shelf}/5")),
    ] {
        world
            .refused((method, &path), Value::Null, 404, 10060)
            .await;
    }
    world
        .refused(("GET", "/sticker-packs/5"), Value::Null, 404, 10061)
        .await;

    let send = format!("/channels/{}/messages", world.general);
    world
        .refused(("POST", &send), json!({"sticker_ids": ["5"]}), 400, 50081)
        .await;
    let said = world
        .say(json!({"content": "hi", "sticker_ids": ["5"]}))
        .await;
    assert_eq!(said["content"], "hi");
}
