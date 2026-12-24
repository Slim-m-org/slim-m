// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Adding, renaming and removing custom emoji, and who is told.

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use serde_json::{Value, json};
use slimm_discord::gateway::intent;
use slimm_server::permissions::Permissions;
use slimm_server::ratelimit::Class;

use super::limits::{leave, limited_with};
use super::socket::{EVERYTHING, Live};
use super::support::images::{animated_gif, small_png};
use super::world::{PLAIN, World};

pub const MANAGES: i64 = PLAIN | Permissions::MANAGE_SERVER.bits();

pub fn asked(name: &str, kind: &str, bytes: &[u8]) -> Value {
    let image = format!("data:image/{kind};base64,{}", STANDARD.encode(bytes));
    json!({"name": name, "image": image, "roles": []})
}

pub fn still(name: &str) -> Value {
    asked(name, "png", &small_png())
}

pub fn shelf(world: &World) -> String {
    format!("/guilds/{}/emojis", world.guild)
}

pub fn own_shelf(world: &World) -> String {
    format!("/applications/{}/emojis", world.bot_id)
}

pub fn at(shelf: &str, emoji: &Value) -> String {
    format!("{shelf}/{}", emoji["id"].as_str().unwrap())
}

pub fn names(emoji: &Value) -> Vec<&str> {
    let all = emoji.as_array().unwrap().iter();
    all.map(|one| one["name"].as_str().unwrap()).collect()
}

/// An emoji a person added in the app.
pub async fn native_emoji(world: &World, name: &str) {
    let image = json!({"name": name, "data": STANDARD.encode(animated_gif())});
    let body = json!({"images": [image]});
    let token = &world.app.admin.token;
    world.native(token, "POST", "/emoji/bulk", body).await;
}

#[tokio::test]
async fn a_bot_adds_renames_and_removes_emoji_and_every_change_is_told() {
    let world = World::with("emoji-change", MANAGES).await;
    let mut live = Live::start(&world, EVERYTHING | intent::GUILD_EXPRESSIONS).await;
    let shelf = shelf(&world);

    let made = world.call("POST", &shelf, still("Blob")).await;
    assert_eq!(made.status.as_u16(), 201, "{}", made.body);
    let made = made.body;
    assert_eq!(
        (&made["name"], &made["animated"]),
        (&json!("blob"), &json!(false))
    );
    assert_eq!(made["user"]["id"], world.bot_id.as_str());
    let told = live.next("GUILD_EMOJIS_UPDATE").await;
    assert_eq!(told["guild_id"], world.guild.as_str());
    assert_eq!(told["emojis"], json!([made]));

    let path = at(&shelf, &made);
    let renamed = world.ok("PATCH", &path, json!({"name": "wave_back"})).await;
    assert_eq!(
        names(&live.next("GUILD_EMOJIS_UPDATE").await["emojis"]),
        ["wave_back"]
    );
    assert_eq!(
        (&renamed["id"], &renamed["name"]),
        (&made["id"], &json!("wave_back"))
    );
    assert_eq!(world.get(&path).await, renamed);
    let same = world.ok("PATCH", &path, json!({"roles": []})).await;
    assert_eq!(same, renamed);

    let gone = world.call("DELETE", &path, Value::Null).await;
    assert_eq!(gone.status.as_u16(), 204);
    loop {
        if names(&live.next("GUILD_EMOJIS_UPDATE").await["emojis"]).is_empty() {
            break;
        }
    }
    for method in ["GET", "PATCH", "DELETE"] {
        let body = json!({"name": "again"});
        world.refused((method, &path), body, 404, 10014).await;
    }
}

#[tokio::test]
async fn an_emoji_added_in_the_app_is_told_only_to_who_asked_for_emoji() {
    let world = World::start("emoji-native").await;
    let mut live = Live::start(&world, EVERYTHING | intent::GUILD_EXPRESSIONS).await;
    let mut other = Live::start(&world, EVERYTHING & !intent::GUILD_EXPRESSIONS).await;
    other.until_quiet().await;
    native_emoji(&world, "party").await;
    let told = live.next("GUILD_EMOJIS_UPDATE").await;
    assert_eq!(
        (names(&told["emojis"]), &told["emojis"][0]["animated"]),
        (vec!["party"], &json!(true))
    );
    let heard = other.until_quiet().await;
    assert!(
        !heard.iter().any(|name| name == "GUILD_EMOJIS_UPDATE"),
        "{heard:?}"
    );
}

#[tokio::test]
async fn text_and_reactions_carry_an_emoji_both_ways_and_reactions_follow_a_new_name() {
    let world = World::with("emoji-use", MANAGES).await;
    let moving = asked("party", "gif", &animated_gif());
    let made = world.ok("POST", &shelf(&world), moving).await;
    let id = made["id"].as_str().unwrap();
    let text = format!("so <a:party:{id}>");
    let sent = world.say(json!({"content": text})).await;
    assert_eq!(sent["content"], text);
    let place = format!("/channels/{}/messages", world.general_uuid);
    assert_eq!(world.member_reads(&place).await[0]["content"], "so :party:");
    world
        .person_says(&world.app.member.token, "me :party:")
        .await;
    let all = format!("/channels/{}/messages", world.general);
    let all = world.get(&all).await;
    assert_eq!(all[0]["content"], format!("me <a:party:{id}>").as_str());

    let message = format!(
        "/channels/{}/messages/{}",
        world.general,
        sent["id"].as_str().unwrap()
    );
    let react = format!("{message}/reactions/party:{id}/@me");
    world.ok("PUT", &react, Value::Null).await;
    let path = at(&shelf(&world), &made);
    world.ok("PATCH", &path, json!({"name": "feast"})).await;
    let shown = &world.get(&message).await["reactions"][0];
    assert_eq!(
        (&shown["emoji"]["id"], &shown["emoji"]["name"]),
        (&json!(id), &json!("feast"))
    );
    assert_eq!((&shown["count"], &shown["me"]), (&json!(1), &json!(true)));
}

#[tokio::test]
async fn a_bot_without_the_right_changes_no_emoji() {
    let world = World::start("emoji-right").await;
    native_emoji(&world, "party").await;
    let all = world.get(&shelf(&world)).await;
    let path = at(&shelf(&world), &all[0]);
    world
        .refused(("POST", &shelf(&world)), still("blob"), 403, 50013)
        .await;
    for body in [json!({"name": "feast"}), json!({"roles": []})] {
        world.refused(("PATCH", &path), body, 403, 50013).await;
    }
    world
        .refused(("DELETE", &path), Value::Null, 403, 50013)
        .await;
    assert_eq!(world.get(&shelf(&world)).await, all);
}

#[tokio::test]
async fn a_refusal_names_the_field_it_is_about() {
    let world = World::with("emoji-refused", MANAGES).await;
    let shelf = shelf(&world);
    native_emoji(&world, "party").await;
    for (field, body) in [
        ("name", still("party")),
        ("name", still("fire")),
        ("name", still("")),
        ("name", still("???")),
        ("image", json!({"name": "blob"})),
        (
            "image",
            json!({"name": "blob", "image": "data:image/png;base64,!"}),
        ),
        ("image", asked("blob", "png", b"not a picture")),
    ] {
        let said = world.refused(("POST", &shelf), body, 400, 50035).await;
        assert!(said["errors"][field]["_errors"][0].is_object(), "{said}");
    }
    let path = at(&shelf, &world.get(&shelf).await[0]);
    let said = world
        .refused(("PATCH", &path), json!({"name": "fire"}), 400, 50035)
        .await;
    assert!(said["errors"]["name"].is_object(), "{said}");
}

#[tokio::test]
async fn a_new_name_is_nobody_elses_and_takes_over_no_reactions() {
    let world = World::with("emoji-clash", MANAGES).await;
    let shelf = shelf(&world);
    let (one, two) = (
        world.ok("POST", &shelf, still("blob_one")).await,
        world.ok("POST", &shelf, still("blob_two")).await,
    );
    let messages = format!("/channels/{}/messages", world.general);
    let mut paths = Vec::new();
    for emoji in [&one, &two] {
        let sent = world.say(json!({"content": "x"})).await;
        let path = format!("{messages}/{}", sent["id"].as_str().unwrap());
        let (name, id) = (&emoji["name"], &emoji["id"]);
        let react = format!(
            "{path}/reactions/{}:{}/@me",
            name.as_str().unwrap(),
            id.as_str().unwrap()
        );
        world.ok("PUT", &react, Value::Null).await;
        paths.push(path);
    }
    let said = world
        .refused(
            ("PATCH", &at(&shelf, &one)),
            json!({"name": "blob_two"}),
            400,
            50035,
        )
        .await;
    assert!(said["errors"]["name"].is_object(), "{said}");
    assert_eq!(names(&world.get(&shelf).await), ["blob_one", "blob_two"]);

    world.ok("DELETE", &at(&shelf, &two), Value::Null).await;
    world
        .ok("PATCH", &at(&shelf, &one), json!({"name": "blob_two"}))
        .await;
    let shown = world.get(&paths[0]).await["reactions"].clone();
    assert_eq!(shown[0]["emoji"]["id"], one["id"], "its own followed");
    let left = world.get(&paths[1]).await["reactions"].clone();
    assert_eq!(left, Value::Null, "the other's did not become its own");
}

/// A bot puts up its whole set when it starts.
#[tokio::test]
async fn emoji_have_a_budget_of_their_own() {
    let (world, limiter, key) = limited_with("emoji-budget", PLAIN).await;
    leave(&limiter, Class::Upload, &key, 0.0);
    let own = own_shelf(&world);
    world.ok("POST", &own, still("blob")).await;
    // Five come back in a second, so the last one is taken here and not by a call that may be slow.
    leave(&limiter, Class::BotOwnEmoji, &key, 0.0);
    let late = world.call("POST", &own, still("blob2")).await;
    assert_eq!(late.status, 429);
    leave(&limiter, Class::BotOwnEmoji, &key, 2.0);
    let large = asked("large", "png", &vec![0; 1024 * 1024 + 1]);
    let said = world.refused(("POST", &own), large, 400, 50035).await;
    assert!(said["errors"]["image"].is_object(), "{said}");
    let path = at(&own, &world.get(&own).await["items"][0]);
    assert!(
        world
            .call("PATCH", &path, json!({"name": "x2"}))
            .await
            .status
            == 200
    );
    assert_eq!(world.get(&own).await["items"].as_array().unwrap().len(), 1);
}

/// Two processes of one bot put up the same set, so half of it is refused for its name.
#[tokio::test]
async fn only_a_picture_that_is_checked_counts_for_the_hour() {
    let (world, limiter, key) = limited_with("emoji-hour-names", PLAIN).await;
    let own = own_shelf(&world);
    leave(&limiter, Class::BotOwnEmojiHourly, &key, 2.0);
    world.ok("POST", &own, still("blob")).await;
    for _ in 0..3 {
        world
            .refused(("POST", &own), still("blob"), 400, 50035)
            .await;
    }
    let broken = asked("broken", "png", b"no picture");
    world.refused(("POST", &own), broken, 400, 50035).await;
    let late = world.call("POST", &own, still("blob2")).await;
    assert_eq!(late.status, 429, "{}", late.body);
}

/// Adding and deleting over and over ends for the hour, and the Space's emoji are not touched.
#[tokio::test]
async fn a_bot_adds_no_more_of_its_own_than_its_hour_allows() {
    let (world, limiter, key) = limited_with("emoji-hour", MANAGES).await;
    let own = own_shelf(&world);
    leave(&limiter, Class::BotOwnEmojiHourly, &key, 1.0);
    let made = world.call("POST", &own, still("blob")).await;
    assert_eq!(made.headers["x-ratelimit-limit"], "15");
    world.ok("DELETE", &at(&own, &made.body), Value::Null).await;
    let late = world.call("POST", &own, still("blob")).await;
    assert_eq!(late.status, 429);
    assert!(
        late.body["retry_after"].as_f64().unwrap() > 1.0,
        "{}",
        late.body
    );
    world.ok("POST", &shelf(&world), still("blob")).await;
}

/// Its address is a third longer than the picture itself.
#[tokio::test]
async fn a_picture_of_the_largest_size_fits() {
    let world = World::with("emoji-heavy", MANAGES).await;
    let mut heavy = small_png();
    heavy.resize(1024 * 1024, 0);
    for shelf in [own_shelf(&world), shelf(&world)] {
        let made = world
            .call("POST", &shelf, asked("heavy", "png", &heavy))
            .await;
        assert!(made.status.is_success(), "{shelf} {}", made.body);
    }
}

/// Discord's own answer for a full server; the bot's application emoji are not the Space's.
#[tokio::test]
async fn a_full_space_is_discords_maximum_and_application_emoji_still_go_in() {
    let world = World::with("emoji-full", MANAGES).await;
    native_emoji(&world, "taken").await;
    let token = &world.app.admin.token;
    let limit = json!({"limit": 1});
    world
        .native(token, "PATCH", "/space/emoji-limit", limit)
        .await;

    let refused = world.call("POST", &shelf(&world), still("blob")).await;
    assert_eq!(refused.status.as_u16(), 400, "{}", refused.body);
    assert_eq!(refused.body["code"], 30_008);

    let own = world.call("POST", &own_shelf(&world), still("own")).await;
    assert_eq!(own.status.as_u16(), 201, "{}", own.body);
}
