// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An account that waits to be let in is nobody to a bot, live and when asked for by its number.

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use super::socket::{EVERYTHING, Live};
use super::support::app::call;
use super::world::{PLAIN, World, number};

/// Bans, which a bot has to ask for by itself.
const GUILD_MODERATION: u64 = 1 << 2;

async fn robin_waits(world: &World) -> String {
    let admin = &world.app.admin.token;
    let open = json!({"join_policy": "open"});
    world.native(admin, "PATCH", "/space/settings", open).await;
    let checks = json!({"approval": true});
    world
        .native(admin, "PATCH", "/space/join-checks", checks)
        .await;
    let body = json!({"username": "robin", "password": "long enough 1", "device_name": "t"});
    let router = &world.app.router;
    let (status, robin) = call(router, "POST", "/auth/register", None, Some(body)).await;
    assert!(status.is_success(), "{robin}");
    robin["user_id"].as_str().unwrap().to_owned()
}

#[tokio::test]
async fn a_bot_hears_nothing_about_somebody_who_waits() {
    let may_ban = PLAIN | Permissions::BAN_MEMBERS.bits() | Permissions::KICK_MEMBERS.bits();
    let world = World::with("waiting", may_ban).await;
    let robin = robin_waits(&world).await;
    let role = world.app.create_role("Fans", 0).await;
    let mut live = Live::start(&world, EVERYTHING | GUILD_MODERATION).await;
    let admin = &world.app.admin.token;
    let several = |more: Value| {
        let mut body = json!({"user_ids": [robin]});
        body.as_object_mut()
            .unwrap()
            .extend(more.as_object().unwrap().clone());
        body
    };
    let minute = json!({"duration_seconds": 60});
    let muted = json!({"muted": true, "deafened": false});
    let of = |what: &str| format!("/members/{robin}/{what}");
    let mut wrong = Vec::new();
    for (method, path, body) in [
        ("PUT", of("timeout"), minute.clone()),
        ("DELETE", of("timeout"), Value::Null),
        ("POST", "/members/bulk-timeout".to_owned(), several(minute)),
        ("PUT", of("voice-silence"), muted),
        ("PUT", of(&format!("roles/{role}")), Value::Null),
        ("DELETE", of(&format!("roles/{role}")), Value::Null),
        ("PUT", of("nickname"), json!({"nickname": "Rob"})),
        ("PUT", of("removal"), json!({})),
        ("DELETE", of("removal"), Value::Null),
        (
            "POST",
            "/members/bulk-removal".to_owned(),
            several(json!({})),
        ),
    ] {
        world.native(admin, method, &path, body).await;
        let names = live.until_quiet().await;
        if !names.is_empty() {
            wrong.push(format!("{method} {path}: {names:?}"));
        }
    }
    assert!(wrong.is_empty(), "{wrong:#?}");
}

#[tokio::test]
async fn a_bot_that_asks_for_somebody_who_waits_is_told_there_is_nobody() {
    let world = World::start("waiting-asked").await;
    let robin = number(&robin_waits(&world).await);
    let mut live = Live::start(&world, EVERYTHING).await;
    let by_number = json!({"guild_id": world.guild, "user_ids": [robin]});
    let everybody = json!({"guild_id": world.guild, "query": "", "limit": 0});
    for asked in [by_number, everybody] {
        live.send(json!({"op": 8, "d": asked})).await;
        let chunk = live.next("GUILD_MEMBERS_CHUNK").await;
        assert!(!chunk["members"].to_string().contains(&robin), "{chunk}");
    }
    let member = format!("/guilds/{}/members/{robin}", world.guild);
    world
        .refused(("GET", &member), Value::Null, 404, 10007)
        .await;
}
