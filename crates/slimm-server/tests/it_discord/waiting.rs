// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An account that waits to be let in is nobody to a bot, live and when asked for by its number.

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use super::channel_edit::{KEEPER, at};
use super::interactions::stage;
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

const VIEW: u64 = 1 << 10;

/// Whether a bot is shown anything about `robin` in `channel`.
fn has_row(channel: &Value, robin: &str) -> bool {
    let rows = channel["permission_overwrites"].as_array().unwrap();
    rows.iter().any(|row| row["id"] == *robin)
}

#[tokio::test]
async fn a_row_on_somebody_who_waits_is_kept_and_shown_to_no_bot() {
    let world = World::with("waiting-row", KEEPER).await;
    let robin = robin_waits(&world).await;
    let admin = world.app.admin.token.clone();
    let category = json!({"name": "Rooms"});
    let category = world.native(&admin, "POST", "/categories", category).await;
    let category = category["id"].as_str().unwrap();
    let rows = format!("/channels/{}/overwrites", world.general_uuid);
    let row = json!({"kind": "member", "id": robin, "allow": 0,
        "deny": Permissions::VIEW_CHANNEL.bits()});
    let shut = json!({"overwrites": [row]});
    let mut live = Live::start(&world, EVERYTHING).await;
    world.native(&admin, "PUT", &rows, shut.clone()).await;
    let above = format!("/categories/{category}/overwrites");
    world.native(&admin, "PUT", &above, shut).await;
    let robin_number = number(&robin);

    let told = live.until_quiet().await;
    assert!(!told.contains(&"CHANNEL_UPDATE".to_owned()), "{told:?}");
    let listed = world.get(&world.channels()).await;
    let listed = listed.as_array().unwrap();
    assert!(listed.iter().any(|one| one["id"] == number(category)));
    for one in listed {
        assert!(!has_row(one, &robin_number), "{one}");
    }

    // A bot sends the whole list back as it knows it, with one more row.
    let general = json!({"id": world.general});
    let mut all = world.get(&at(&general)).await["permission_overwrites"].clone();
    let more = json!({"id": world.guild, "type": 0, "allow": VIEW.to_string(), "deny": "0"});
    all.as_array_mut().unwrap().push(more);
    let changed = json!({"permission_overwrites": all});
    world.ok("PATCH", &at(&general), changed).await;
    let kept = world.native(&admin, "GET", &rows, Value::Null).await;
    assert!(kept.to_string().contains(&robin), "{kept}");

    // It cannot tell a number that waits from one that nobody has.
    for (method, more) in [
        ("PUT", json!({"type": 1, "deny": "1024"})),
        ("DELETE", Value::Null),
    ] {
        let mut answers = Vec::new();
        for id in [&robin_number, &number(&uuid::Uuid::now_v7().to_string())] {
            let path = format!("{}/permissions/{id}", at(&general));
            let answer = world.call(method, &path, more.clone()).await;
            answers.push((answer.status, answer.body));
        }
        assert_eq!(answers[0], answers[1], "{method}");
    }

    let known = world.get(&at(&general)).await["permission_overwrites"].clone();
    live.until_quiet().await;
    let accept = format!("/join/requests/{robin}/accept");
    world.native(&admin, "POST", &accept, Value::Null).await;
    let mut told = Vec::new();
    while told.len() < 2 {
        let channel = live.next("CHANNEL_UPDATE").await;
        assert!(has_row(&channel, &robin_number), "{channel}");
        told.push(channel["id"].clone());
    }
    assert!(told.contains(&json!(world.general)), "{told:?}");
    assert!(told.contains(&json!(number(category))), "{told:?}");

    // What the bot sends may be older than what it was just told.
    let old = json!({"permission_overwrites": known});
    let kept = world.ok("PATCH", &at(&general), old.clone()).await;
    assert!(has_row(&kept, &robin_number), "{kept}");
    // Later the same list means that the row is to go.
    sqlx::query("UPDATE users SET let_in_at = let_in_at - 61000 WHERE username = 'robin'")
        .execute(&world.app.pool)
        .await
        .unwrap();
    let gone = world.ok("PATCH", &at(&general), old).await;
    assert!(!has_row(&gone, &robin_number), "{gone}");
}

#[tokio::test]
async fn a_command_cannot_name_somebody_who_waits() {
    let who = json!([{"type": 6, "name": "who", "description": "x", "required": true}]);
    let ban = json!({"name": "ban", "description": "x", "options": who});
    let mut stage = stage("waiting-named", ban).await;
    robin_waits(&stage.world).await;
    let path = format!("/channels/{}/messages", stage.world.general_uuid);
    let member = &stage.world.app.member.token;
    let router = &stage.world.app.router;
    let mut answers = Vec::new();
    for name in ["robin", "nobody-here"] {
        let typed = json!({"id": uuid::Uuid::now_v7(), "content": format!("/ban @{name}")});
        let sent = call(router, "POST", &path, Some(member), Some(typed)).await;
        answers.push(sent);
    }
    assert_eq!(answers[0], answers[1]);
    let heard = stage.live.until_quiet().await;
    assert!(!heard.contains(&"INTERACTION_CREATE".to_owned()));
}
