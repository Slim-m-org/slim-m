// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Menus of people, roles and channels: each reader picks from what they may see, and an
//! older app is shown nothing more than that.

use serde_json::{Value, json};
use slimm_server::ids::UserId;
use slimm_server::permissions::Permissions;
use uuid::Uuid;

use super::interactions::{Stage, stage};
use super::layouts::{PRIVATE, laid_out, seen};
use super::support::app::call;
use super::support::ws::read_frame_of_type;
use super::world::{World, number};

const PEOPLE: u8 = 5;
const ROLES: u8 = 6;
const EITHER: u8 = 7;
const CHANNELS: u8 = 8;

fn menu(kind: u8) -> Value {
    json!({"type": 1, "components": [
        {"type": kind, "custom_id": "pick", "min_values": 1, "max_values": 2}]})
}

/// A channel that only the bot and `viewers` see.
async fn hidden_channel(world: &World, name: &str, viewers: &[&str]) -> String {
    let id = world.app.create_channel(name).await;
    let admin = &world.app.admin.token;
    let roles = world.native(admin, "GET", "/roles", Value::Null).await;
    let everyone = roles.as_array().unwrap().iter();
    let mut everyone = everyone.filter(|role| role["is_everyone"] == true);
    let everyone = everyone.next().unwrap()["id"].as_str().unwrap();
    let sees = Permissions::VIEW_CHANNEL.bits();
    let place = format!("/channels/{id}/overwrites");
    let deny = json!({"allow": 0, "deny": sees});
    let of_all = format!("{place}/role/{everyone}");
    world.native(admin, "PUT", &of_all, deny).await;
    for viewer in viewers.iter().chain([&world.bot_uuid.as_str()]) {
        let allow = json!({"allow": sees, "deny": 0});
        let of_one = format!("{place}/member/{viewer}");
        world.native(admin, "PUT", &of_one, allow).await;
    }
    id
}

fn names(rows: &Value) -> Vec<String> {
    let options = rows[0]["select"]["options"].as_array().unwrap().iter();
    let mut names: Vec<_> = options
        .map(|one| one["label"].as_str().unwrap().to_owned())
        .collect();
    names.sort();
    names
}

async fn picks(stage: &Stage, message: &str, values: Value) -> (u16, Value) {
    let general = &stage.world.general_uuid;
    let path = format!("/channels/{general}/messages/{message}/interactions");
    let body = json!({"id": Uuid::now_v7(), "custom_id": "pick", "values": values});
    let token = &stage.world.app.member.token;
    let (status, said) = call(
        &stage.world.app.router,
        "POST",
        &path,
        Some(token),
        Some(body),
    )
    .await;
    (status.as_u16(), said)
}

#[tokio::test]
async fn a_channel_menu_names_no_channel_its_reader_cannot_see() {
    let mut stage = stage("picks-channel", json!({"name": "x", "description": "x"})).await;
    let mut client = stage.client().await;
    let member = stage.world.app.member.id.to_string();
    let secret = hidden_channel(&stage.world, "secret-plans", &[]).await;
    let theirs = hidden_channel(&stage.world, "for-the-member", &[&member]).await;

    let mut id = String::new();
    for body in [
        json!({"content": "x", "components": [menu(CHANNELS)]}),
        laid_out(json!([menu(CHANNELS)])),
    ] {
        stage.world.say(body).await;
        let shown = seen(&stage.world).await;
        assert_eq!(names(&shown["components"]), ["general"], "{shown}");
        assert_eq!(shown["components"][0]["select"]["picks"], "channels");
        assert!(!shown.to_string().contains(&secret), "nor its id: {shown}");
        id = shown["id"].as_str().unwrap().to_owned();
    }

    // Their own app offers what they see, in a list of its own.
    let (status, said) = picks(&stage, &id, json!([theirs])).await;
    assert_eq!(status, 200, "{said}");
    let press = stage.interaction().await;
    let numbered = number(&theirs);
    assert_eq!(press["data"]["component_type"], CHANNELS);
    assert_eq!(press["data"]["values"], json!([numbered]));
    let resolved = &press["data"]["resolved"]["channels"][&numbered];
    assert_eq!(resolved["name"], "for-the-member", "{press}");

    for wrong in [
        json!([secret]),
        json!([Uuid::now_v7()]),
        json!([member]),
        json!([theirs, theirs.to_uppercase()]),
        json!([]),
        json!(["general"]),
    ] {
        let (status, said) = picks(&stage, &id, wrong.clone()).await;
        assert_eq!(status, 400, "{wrong}: {said}");
    }

    let run = stage.run(json!([]), None).await;
    let data = json!({"content": "x", "flags": PRIVATE, "components": [menu(CHANNELS)]});
    let answered = stage.answer(&run, json!({"type": 4, "data": data})).await;
    assert_eq!(answered.status, 200, "{}", answered.body);
    let frame = read_frame_of_type(&mut client, "message.ephemeral").await;
    let shown = names(&frame["message"]["components"]);
    assert_eq!(shown, ["for-the-member", "general"], "the reader's own");
}

/// A bot checks its own rights in the channel somebody picked before it takes it.
#[tokio::test]
async fn a_picked_channel_says_what_the_person_and_the_bot_may_do_there() {
    let mut stage = stage("picks-rights", json!({"name": "x", "description": "x"})).await;
    let member = stage.world.app.member.id;
    let quiet = stage.world.app.create_channel("quiet").await;
    let path = format!("/channels/{quiet}/overwrites/member/{member}");
    let deny = json!({"allow": 0, "deny": Permissions::SEND_MESSAGES.bits()});
    let admin = &stage.world.app.admin.token;
    stage.world.native(admin, "PUT", &path, deny).await;
    let menu = json!({"content": "x", "components": [menu(CHANNELS)]});
    stage.world.say(menu).await;
    let id = seen(&stage.world).await["id"].as_str().unwrap().to_owned();
    let (status, said) = picks(&stage, &id, json!([quiet])).await;
    assert_eq!(status, 200, "{said}");
    let press = stage.interaction().await;
    let resolved = &press["data"]["resolved"]["channels"][&number(&quiet)];
    let writes = |field: &str| {
        let bits: i64 = resolved[field].as_str().unwrap().parse().unwrap();
        bits & (1 << 11) != 0
    };
    assert!(!writes("permissions"), "the person's own: {press}");
    assert!(writes("app_permissions"), "the bot's: {press}");
}

#[tokio::test]
async fn a_channel_menu_keeps_to_the_kinds_it_asks_for() {
    let stage = stage("picks-kinds", json!({"name": "x", "description": "x"})).await;
    let app = &stage.world.app;
    let voice = app.store.create_channel("lounge", "voice").await.unwrap();
    let mut rows = menu(CHANNELS);
    rows["components"][0]["channel_types"] = json!([2]);
    stage
        .world
        .say(json!({"content": "x", "components": [rows]}))
        .await;
    let shown = seen(&stage.world).await;
    assert_eq!(names(&shown["components"]), ["lounge"]);
    let id = shown["id"].as_str().unwrap();
    let text = json!([stage.world.general_uuid]);
    assert_eq!(picks(&stage, id, text).await.0, 400);
    let (status, said) = picks(&stage, id, json!([voice.id.to_string()])).await;
    assert_eq!(status, 200, "{said}");
}

#[tokio::test]
async fn whoever_is_not_among_the_first_can_be_picked_as_well() {
    let mut stage = stage("picks-people", json!({"name": "x", "description": "x"})).await;
    let mut last = UserId(Uuid::nil());
    for number in 0..30 {
        let name = format!("person{number}");
        let made = stage.world.app.store.create_user(&name, &name).await;
        last = made.unwrap().id;
    }
    stage
        .world
        .say(json!({"content": "x", "components": [menu(PEOPLE)]}))
        .await;
    let shown = seen(&stage.world).await;
    assert_eq!(names(&shown["components"]).len(), 25, "for an older app");
    let id = shown["id"].as_str().unwrap();
    let (status, said) = picks(&stage, id, json!([last.to_string()])).await;
    assert_eq!(status, 200, "{said}");
    let press = stage.interaction().await;
    let numbered = number(&last.to_string());
    assert_eq!(press["data"]["values"], json!([numbered]));
    let user = &press["data"]["resolved"]["users"][&numbered];
    assert_eq!(user["username"], "person29", "{press}");
}

#[tokio::test]
async fn a_role_menu_names_only_roles_somebody_holds() {
    let mut stage = stage("picks-roles", json!({"name": "x", "description": "x"})).await;
    let app = &stage.world.app;
    let held = app.create_role("Painters", 0).await;
    app.create_role("Planned layoffs", 0).await;
    let place = format!("/members/{}/roles/{held}", app.member.id);
    let admin = app.admin.token.clone();
    stage.world.native(&admin, "PUT", &place, Value::Null).await;
    for (kind, picks) in [(ROLES, "roles"), (EITHER, "people_and_roles")] {
        let body = json!({"content": "x", "components": [menu(kind)]});
        stage.world.say(body).await;
        let shown = seen(&stage.world).await;
        assert_eq!(shown["components"][0]["select"]["picks"], picks);
        let names = names(&shown["components"]);
        assert!(names.contains(&"Painters".to_owned()), "{names:?}");
        assert!(!names.contains(&"Planned layoffs".to_owned()), "{names:?}");
    }
    let member = stage.world.app.member.id.to_string();
    let shown = seen(&stage.world).await;
    let id = shown["id"].as_str().unwrap();
    let (status, said) = picks(&stage, id, json!([member, held])).await;
    assert_eq!(status, 200, "{said}");
    let press = stage.interaction().await;
    let values = json!([number(&member), number(&held)]);
    assert_eq!(press["data"]["values"], values);
    let resolved = &press["data"]["resolved"];
    assert_eq!(resolved["roles"][number(&held)]["name"], "Painters");
    assert_eq!(resolved["users"][number(&member)]["username"], "member");
}

#[tokio::test]
async fn a_native_bot_can_ask_for_such_a_menu_too() {
    let world = World::start("picks-native").await;
    let path = format!("/channels/{}/messages", world.general_uuid);
    let send = |select: Value| json!({"id": Uuid::now_v7(), "content": "x", "components": [{"select": select}]});
    // Its own options would be words of the bot's under the names of others.
    let forged = json!([{"label": "Nobody", "value": "x"}]);
    let menu = json!({"custom_id": "a", "picks": "people", "max_values": 25, "options": forged});
    let sent = world.native(&world.bot, "POST", &path, send(menu)).await;
    let shown = names(&sent["components"]);
    assert!(shown.contains(&"member".to_owned()), "{shown:?}");
    assert!(!shown.contains(&"Nobody".to_owned()), "{shown:?}");
    for wrong in [
        json!({"custom_id": "a", "picks": "people", "max_values": 26}),
        json!({"custom_id": "a", "picks": "select"}),
        json!({"custom_id": "a", "picks": "channels", "channel_kinds": ["forum"]}),
        json!({"custom_id": "a"}),
    ] {
        let body = Some(send(wrong.clone()));
        let (status, said) = call(&world.app.router, "POST", &path, Some(&world.bot), body).await;
        assert_eq!(status, 400, "{wrong}: {said}");
    }
}
