// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Telling a bot once more that it was added to the server.

use std::time::{Duration, Instant};

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use super::socket::{EVERYTHING, Live, listen};
use super::world::{PLAIN, World, make_bot};

impl World {
    async fn announce(&self, bot: &str, token: &str) -> (u16, Value) {
        let path = format!("/bots/{bot}/announce");
        let (status, said) = self.app.call("POST", &path, token, None).await;
        (status.as_u16(), said)
    }
}

#[tokio::test]
async fn a_running_bot_hears_that_it_is_added_once_more() {
    let world = World::start("announce").await;
    world.app.create_channel("desk").await;
    let addr = listen(&world).await;
    let mut first = Live::open(addr, "").await;
    first.identify(&world.bot, EVERYTHING).await;
    let opening = first.next("GUILD_CREATE").await;
    let (other, other_id) = make_bot(&world.app, "other", PLAIN).await;
    let mut second = Live::open(addr, "").await;
    second.identify(&other, EVERYTHING).await;
    second.next("GUILD_CREATE").await;
    first.until_quiet().await;
    second.until_quiet().await;

    let admin = &world.app.admin.token;
    let done = world.announce(&world.bot_uuid, admin).await;
    assert_eq!(done, (204, Value::Null));
    let gone = first.next("GUILD_DELETE").await;
    let left = Instant::now();
    // While the bot is away a second press is refused, and costs none of the bot's three.
    let (status, said) = world.announce(&world.bot_uuid, admin).await;
    assert_eq!((status, &said["retry_after_seconds"]), (429, &json!(2)));
    assert_eq!(gone, json!({"id": world.guild}));
    let back = first.next("GUILD_CREATE").await;
    // A bot that deletes and makes its record side by side needs the first done before the second.
    let away = left.elapsed();
    assert!(away >= Duration::from_millis(1800), "back after {away:?}");
    // discord.py takes a server with this field for one that was away, not for a new one.
    assert_eq!(opening["unavailable"], false);
    assert!(back.get("unavailable").is_none(), "{}", back["unavailable"]);
    for same in ["id", "name", "channels", "joined_at"] {
        assert_eq!(back[same], opening[same], "{same}");
    }
    // As it is now, with the bot that came since and its role.
    for more in ["members", "roles"] {
        let count = |guild: &Value| guild[more].as_array().unwrap().len();
        assert_eq!(count(&back), count(&opening) + 1, "{more}");
    }
    // Nobody else hears of it, and what comes later reaches the bot as before.
    let heard = second.until_quiet().await;
    assert!(!heard.contains(&"GUILD_CREATE".to_owned()), "{heard:?}");
    let member = &world.app.member.token;
    world.person_says(member, "still here?").await;
    let said = first.next("MESSAGE_CREATE").await;
    assert_eq!(said["content"], "still here?");
    let log = world.native(admin, "GET", "/space/audit-log", Value::Null);
    let log = log.await;
    let line = log.to_string();
    assert!(line.contains("bot.announce"), "{line}");
    assert!(line.contains(&world.bot_uuid) && !line.contains(&other_id));

    for _ in 0..2 {
        assert_eq!(world.announce(&world.bot_uuid, admin).await.0, 204);
        first.next("GUILD_DELETE").await;
        first.next("GUILD_CREATE").await;
    }
    let (status, said) = world.announce(&world.bot_uuid, admin).await;
    assert_eq!(status, 429, "{said}");
    assert!(said["retry_after_seconds"].as_i64().unwrap() > 60, "{said}");
    assert_eq!(world.announce(&other_id, admin).await.0, 204);
}

#[tokio::test]
async fn only_a_person_who_manages_the_server_has_a_connected_bot_told() {
    let world = World::with(
        "announce-refused",
        PLAIN | Permissions::MANAGE_SERVER.bits(),
    )
    .await;
    let admin = &world.app.admin.token;
    let (status, said) = world.announce(&world.bot_uuid, admin).await;
    assert_eq!((status, &said["code"]), (409, &json!("bot_not_connected")));
    let live = Live::start(&world, EVERYTHING).await;
    for (who, token) in [("member", &world.app.member.token), ("bot", &world.bot)] {
        let (status, said) = world.announce(&world.bot_uuid, token).await;
        assert_eq!(status, 403, "{who} {said}");
    }
    let person = world.app.member.id.to_string();
    assert_eq!(world.announce(&person, admin).await.0, 404);
    // It may come back to its session, but nobody knows whether it will.
    let _ = live.cut();
    let mut last = 0;
    for _ in 0..40 {
        last = world.announce(&world.bot_uuid, admin).await.0;
        if last == 409 {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    assert_eq!(last, 409);
}
