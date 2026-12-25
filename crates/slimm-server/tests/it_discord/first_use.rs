// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The compatible API is not made before a Space has somebody to use it, and then without a restart.

use serde_json::{Value, json};
use uuid::Uuid;

use super::socket::{EVERYTHING, Live, listen};
use super::support::app::TestApp;
use super::world::{PLAIN, World, make_bot, number};

const PATHS: [(&str, u16); 7] = [
    ("/api/v10/gateway", 401),
    ("/api/users/@me", 401),
    ("/api", 401),
    ("/gateway", 401),
    ("/gateway/voice", 401),
    ("/cdn/embed/avatars/0.png", 404),
    ("/apiary", 404),
];

/// Two roles from before anything had a number, which spell the same one.
async fn add_old_twins(app: &TestApp) -> [Uuid; 2] {
    let ms = 1_700_000_000_000_i64;
    let id = |n: u128| Uuid::from_u128(((ms as u128) << 80) | (7 << 76) | (0b10 << 62) | n);
    let twins = [id(0), id(1 << 30)];
    for (at, id) in (100_i64..).zip(twins) {
        let row = "INSERT INTO roles (id, name, permissions, is_everyone, position, created_at)
                   VALUES (?, ?, 0, 0, ?, ?)";
        let row = sqlx::query(row).bind(id).bind(format!("old {at}"));
        let row = row.bind(at).bind(ms + at);
        row.execute(&app.pool).await.unwrap();
    }
    twins
}

async fn own_numbers(app: &TestApp) -> i64 {
    let count = sqlx::query_scalar("SELECT COUNT(*) FROM discord_id_overrides");
    count.fetch_one(&app.pool).await.unwrap()
}

#[tokio::test]
async fn nothing_is_there_until_a_bot_is_and_then_all_of_it() {
    let app = TestApp::start("discord-first-use").await;
    add_old_twins(&app).await;
    let member = &app.member.token;
    for (path, status) in PATHS {
        let (said, _) = app.call("GET", path, member, None).await;
        assert_eq!(said, status, "{path}");
    }
    // The app offers it all the same, or nobody could begin.
    let (_, version) = app.call("GET", "/version", member, None).await;
    let served = version["capabilities"].as_array().unwrap();
    assert!(served.contains(&json!("discord_api")));
    assert_eq!(own_numbers(&app).await, 0, "no number was looked at");

    make_bot(&app, "first", PLAIN).await;
    let (said, _) = app.call("GET", "/api/v10/gateway", "", None).await;
    assert_eq!(said, 200);
    assert_eq!(own_numbers(&app).await, 1, "before the first answer");
    let world = World::in_app(app, PLAIN).await;
    let roles = world.get(&format!("/guilds/{}/roles", world.guild)).await;
    let mut numbers: Vec<_> = roles.as_array().unwrap().iter().map(id_of).collect();
    let all = numbers.len();
    numbers.sort_unstable();
    numbers.dedup();
    assert_eq!(numbers.len(), all, "{roles}");
}

fn id_of(of: &Value) -> &str {
    of["id"].as_str().unwrap()
}

/// The connection that is the first call of all gets each message from then on, also those that
/// are sent while the rest is being made for others.
#[tokio::test(flavor = "multi_thread")]
async fn a_bot_that_connects_first_misses_nothing() {
    let app = TestApp::start("discord-first-socket").await;
    let bot = json!({"username": "helper", "permissions": PLAIN});
    let made = app.call("POST", "/bots", &app.admin.token, Some(bot)).await;
    let made = made.1;
    let general_uuid = app.general_channel().await;
    let bot_uuid = made["bot"]["user_id"].as_str().unwrap().to_owned();
    let world = World {
        bot: made["discord_token"].as_str().unwrap().to_owned(),
        bot_id: number(&bot_uuid),
        bot_uuid,
        guild: String::new(),
        general: number(&general_uuid),
        general_uuid,
        app,
    };
    let addr = listen(&world).await;
    let (mut live, _) = tokio::join!(Live::open(addr, ""), Live::open(addr, ""));
    live.identify(&world.bot, EVERYTHING).await;
    let member = &world.app.member.token;
    for n in 0..5 {
        world.person_says(member, &format!("words {n}")).await;
    }
    for n in 0..5 {
        let told = live.next("MESSAGE_CREATE").await;
        assert_eq!(told["content"], format!("words {n}"));
    }
}

/// A webhook's address is a token of its own, and needs no bot.
#[tokio::test]
async fn a_webhook_is_somebody_to_use_it() {
    let app = TestApp::start("discord-first-hook").await;
    let channel = app.general_channel().await;
    let hook = Some(json!({"channel_id": channel, "label": "builds"}));
    let admin = &app.admin.token;
    let (status, made) = app.call("POST", "/webhooks", admin, hook).await;
    assert!(status.is_success(), "{made}");
    let (said, _) = app.call("GET", "/api/v10/gateway", "", None).await;
    assert_eq!(said, 200);
}
