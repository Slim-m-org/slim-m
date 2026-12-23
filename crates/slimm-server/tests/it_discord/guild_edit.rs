// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Changing the server's settings, and the questions about things it does not have.

use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use super::hidden::hide;
use super::socket::{EVERYTHING, Live};
use super::world::{PLAIN, World, make_bot, number};

const MANAGER: i64 = PLAIN | Permissions::MANAGE_SERVER.bits();
const PIXEL: &str = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==";

impl World {
    fn here(&self) -> String {
        format!("/guilds/{}", self.guild)
    }

    /// The status of a picture's address, as somebody without a token loads it.
    async fn loads(&self, path: &str) -> StatusCode {
        let request = Request::get(path).body(Body::empty()).unwrap();
        self.raw(request).await.status
    }
}

#[tokio::test]
async fn the_name_the_text_and_the_pictures_change() {
    let world = World::with("guild-edit", MANAGER).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let change =
        json!({"name": "Tea house", "description": "Quiet", "icon": PIXEL, "banner": PIXEL});
    let now = world.ok("PATCH", &world.here(), change).await;
    assert_eq!(
        (&now["name"], &now["description"]),
        (&json!("Tea house"), &json!("Quiet"))
    );
    let mut told = live.next("GUILD_UPDATE").await;
    while told["banner"].is_null() {
        told = live.next("GUILD_UPDATE").await;
    }
    assert_eq!((&told["name"], &told["icon"]), (&now["name"], &now["icon"]));
    for (kind, picture) in [("icons", &now["icon"]), ("banners", &now["banner"])] {
        let picture = picture.as_str().unwrap();
        let base = format!("/cdn/{kind}/{}", world.guild);
        assert_eq!(
            world.loads(&format!("{base}/{picture}.png?size=64")).await,
            200
        );
        let guess = "0".repeat(picture.len());
        assert_eq!(world.loads(&format!("{base}/{guess}.png")).await, 404);
    }
    // What is not named stays, and null takes it away.
    let now = world
        .ok("PATCH", &world.here(), json!({"icon": null}))
        .await;
    assert_eq!(
        (&now["icon"], &now["name"], &now["description"]),
        (&Value::Null, &json!("Tea house"), &json!("Quiet"))
    );
    assert!(now["banner"].is_string());
    assert_eq!(world.get(&world.here()).await, now);
}

#[tokio::test]
async fn welcomes_and_the_quiet_room_are_settings_there_too() {
    let world = World::with("guild-edit-places", MANAGER).await;
    let admin = &world.app.admin.token;
    let room = json!({"name": "Quiet", "kind": "voice"});
    let room = world.native(admin, "POST", "/channels", room).await;
    let room = number(room["id"].as_str().unwrap());
    let change = json!({"system_channel_id": world.general, "system_channel_flags": 0,
        "afk_channel_id": room, "afk_timeout": 900});
    let now = world.ok("PATCH", &world.here(), change).await;
    assert_eq!(
        (
            &now["system_channel_id"],
            &now["afk_channel_id"],
            &now["afk_timeout"]
        ),
        (&json!(world.general), &json!(room), &json!(900))
    );
    assert_eq!(now["system_channel_flags"].as_i64().unwrap() & 1, 0);
    let native = world.native(admin, "GET", "/space/afk", Value::Null).await;
    assert_eq!(
        (&native["timeout_minutes"], &native["action"]),
        (&json!(15), &json!("move"))
    );
    let change = json!({"system_channel_id": null, "afk_channel_id": null});
    let now = world.ok("PATCH", &world.here(), change).await;
    assert_eq!(
        (&now["system_channel_id"], &now["afk_channel_id"]),
        (&Value::Null, &Value::Null)
    );
    assert_eq!(now["system_channel_flags"].as_i64().unwrap() & 1, 1);
    let native = world.native(admin, "GET", "/space/afk", Value::Null).await;
    assert_eq!(native["timeout_minutes"], 0);
    let text = json!({"afk_channel_id": world.general});
    world
        .refused(("PATCH", &world.here()), text, 400, 50035)
        .await;
}

#[tokio::test]
async fn what_does_not_exist_here_can_only_stay_as_it_is() {
    let world = World::with("guild-edit-fixed", MANAGER).await;
    let now = world.get(&world.here()).await;
    let same = json!({"name": now["name"], "verification_level": now["verification_level"],
        "preferred_locale": now["preferred_locale"], "features": now["features"], "splash": null,
        "owner_id": now["owner_id"]});
    world.ok("PATCH", &world.here(), same).await;
    for wrong in [
        json!({"verification_level": 3}),
        json!({"name": "x"}),
        json!({"name": "\u{200B}\u{200B}"}),
        json!({"icon": "not a picture"}),
        json!({"afk_timeout": 7}),
        json!({"description": "x".repeat(281)}),
    ] {
        let refused = world
            .refused(("PATCH", &world.here()), wrong, 400, 50035)
            .await;
        assert!(refused["errors"].is_object());
    }
    let owner = json!({"owner_id": world.bot_id});
    world
        .refused(("PATCH", &world.here()), owner, 403, 50013)
        .await;
    assert_eq!(world.get(&world.here()).await, now);
}

#[tokio::test]
async fn only_who_manages_the_server_changes_it() {
    let world = World::with("guild-edit-rights", PLAIN).await;
    let before = world.get(&world.here()).await;
    for change in [json!({"name": "Mine"}), json!({})] {
        world
            .refused(("PATCH", &world.here()), change, 403, 50013)
            .await;
    }
    for asked in ["widget", "vanity-url", "templates"] {
        let path = format!("{}/{asked}", world.here());
        world.refused(("GET", &path), Value::Null, 403, 50013).await;
    }
    assert_eq!(world.get(&world.here()).await, before);
    world
        .refused(("PATCH", "/guilds/5"), json!({"name": "Mine"}), 404, 10004)
        .await;
}

#[tokio::test]
async fn a_setting_never_names_a_channel_the_bot_does_not_see() {
    let world = World::with("guild-edit-hidden", 0).await;
    world.give_everyone(MANAGER).await;
    let admin = &world.app.admin.token;
    let staff = world.app.create_channel("staff").await;
    let body = json!({"kind": "voice", "name": "Back room"});
    let room = world.native(admin, "POST", "/channels", body).await;
    let room = room["id"].as_str().unwrap().to_owned();
    let afk = json!({"timeout_minutes": 5, "action": "move", "channel_id": room});
    world.native(admin, "PATCH", "/space/afk", afk).await;
    let welcome = json!({"welcome_enabled": true, "welcome_channel_id": staff});
    world
        .native(admin, "PATCH", "/space/settings", welcome)
        .await;
    hide(&world, &staff).await;
    hide(&world, &room).await;
    let (other, _) = make_bot(&world.app, "other", PLAIN).await;
    let shown = world
        .call_as(&other, "GET", &world.here(), Value::Null)
        .await;
    assert_eq!(
        (
            &shown.body["system_channel_id"],
            &shown.body["afk_channel_id"]
        ),
        (&Value::Null, &Value::Null)
    );
    for field in ["system_channel_id", "afk_channel_id"] {
        let mut change = json!({});
        change[field] = json!(number(&staff));
        world
            .refused(("PATCH", &world.here()), change, 403, 50001)
            .await;
    }
}

#[tokio::test]
async fn what_the_server_does_not_have_is_answered_as_there() {
    let world = World::with("guild-facts", MANAGER).await;
    let here = world.here();
    let regions = world.get("/voice/regions").await;
    let guild = world.get(&here).await;
    assert_eq!(regions[0]["id"], guild["region"]);
    assert_eq!(world.get(&format!("{here}/regions")).await, regions);
    let preview = world.get(&format!("{here}/preview")).await;
    assert_eq!(preview["name"], guild["name"]);
    assert!(preview["approximate_member_count"].as_i64().unwrap() >= 3);
    let widget = world.get(&format!("{here}/widget")).await;
    assert_eq!(widget["enabled"], false);
    world
        .refused(
            ("GET", &format!("{here}/widget.json")),
            Value::Null,
            403,
            50004,
        )
        .await;
    world
        .refused(
            ("GET", &format!("{here}/welcome-screen")),
            Value::Null,
            404,
            10069,
        )
        .await;
    assert_eq!(
        world.get(&format!("{here}/vanity-url")).await["code"],
        Value::Null
    );
    assert_eq!(
        world.get(&format!("{here}/onboarding")).await["enabled"],
        false
    );
    assert_eq!(world.get(&format!("{here}/templates")).await, json!([]));
    world
        .ok("GET", &format!("{here}/new-member-welcome"), Value::Null)
        .await;
}
