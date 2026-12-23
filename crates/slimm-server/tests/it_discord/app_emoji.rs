// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Emoji of a bot's own application: no right is needed, and nobody else uses them.

use std::io::Cursor;

use axum::body::{Body, to_bytes};
use axum::http::Request;
use image::{DynamicImage, ImageFormat};
use serde_json::{Value, json};
use slimm_discord::gateway::intent;
use tower::ServiceExt;
use uuid::Uuid;

use super::emoji::{asked, at, names, native_emoji, own_shelf, shelf, still};
use super::socket::{EVERYTHING, Live};
use super::world::{PLAIN, World, make_bot, number};

/// How a bot writes an emoji it was given.
fn written(emoji: &Value) -> String {
    let text = |key: &str| emoji[key].as_str().unwrap().to_owned();
    format!("<:{}:{}>", text("name"), text("id"))
}

impl World {
    async fn own_emoji(&self, name: &str) -> Value {
        self.ok("POST", &own_shelf(self), still(name)).await
    }

    /// The list the app reads, of the bots' emoji or of the Space's.
    async fn native_list(&self, of_bots: bool) -> Vec<Value> {
        let all = self.member_reads("/emoji").await;
        let all = all.as_array().unwrap().iter();
        all.filter(|one| one.get("bot").is_some() == of_bots)
            .cloned()
            .collect()
    }

    async fn newest_native_text(&self) -> String {
        let path = format!("/channels/{}/messages", self.general_uuid);
        let all = self.member_reads(&path).await;
        all[0]["content"].as_str().unwrap().to_owned()
    }

    async fn react(&self, token: &str, message: &str, emoji: &str) -> u16 {
        let path = format!("/messages/{message}/reactions/{emoji}");
        self.app.call("PUT", &path, token, None).await.0.as_u16()
    }
}

#[tokio::test]
async fn a_bot_keeps_emoji_of_its_own_without_any_right() {
    let world = World::start("app-emoji").await;
    native_emoji(&world, "party").await;
    let own = own_shelf(&world);
    assert_eq!(world.get(&own).await, json!({"items": []}));
    let mut live = Live::start(&world, EVERYTHING | intent::GUILD_EXPRESSIONS).await;
    let made = world.own_emoji("Blob").await;
    assert_eq!(
        (&made["name"], &made["user"]["id"]),
        (&json!("Blob"), &json!(world.bot_id))
    );
    assert_eq!(world.get(&own).await, json!({"items": [made]}));
    assert_eq!(world.get(&at(&own, &made)).await, made);

    let path = at(&own, &made);
    let renamed = world.ok("PATCH", &path, json!({"name": "drop"})).await;
    assert_eq!(
        (&renamed["name"], &renamed["id"]),
        (&json!("drop"), &made["id"])
    );
    let said = world
        .refused(("POST", &own), still("drop"), 400, 50035)
        .await;
    assert!(said["errors"]["name"].is_object(), "{said}");
    for (name, field) in [("a", 201), ("no spaces", 400), ("", 400)] {
        let reply = world.call("POST", &own, still(name)).await;
        assert_eq!(reply.status, field, "{name} {}", reply.body);
    }

    // The guild's list, its routes and its events know nothing of them, nor these of the guild's.
    let shelf = shelf(&world);
    let everybodys = world.get(&shelf).await;
    assert_eq!(names(&everybodys), ["party"]);
    let rename = json!({"name": "mine"});
    for wrong in [at(&shelf, &made), at(&own, &everybodys[0])] {
        for method in ["GET", "PATCH", "DELETE"] {
            world
                .refused((method, &wrong), rename.clone(), 404, 10014)
                .await;
        }
    }
    let heard = live.until_quiet().await;
    assert!(
        !heard.contains(&"GUILD_EMOJIS_UPDATE".to_owned()),
        "{heard:?}"
    );
    world.ok("DELETE", &path, Value::Null).await;
    world.refused(("GET", &path), Value::Null, 404, 10014).await;

    let foreign = format!("/applications/{}/emojis", world.member_number());
    for (method, body) in [("GET", Value::Null), ("POST", still("blob"))] {
        world.refused((method, &foreign), body, 404, 10002).await;
    }
}

/// Whichever came first, and with the name the other way round too.
/// Bots bring pictures up to 2048 pixels wide, which Discord takes and makes small.
#[tokio::test]
async fn a_wide_picture_is_made_small() {
    let world = World::start("app-emoji-wide").await;
    let mut wide = Cursor::new(Vec::new());
    let picture = DynamicImage::new_rgba8(2048, 1024);
    picture.write_to(&mut wide, ImageFormat::Png).unwrap();
    let wide = asked("wide", "png", &wide.into_inner());
    world.ok("POST", &own_shelf(&world), wide).await;
    let listed = &world.native_list(true).await[0];
    let path = format!("/emoji/{}/image", listed["id"].as_str().unwrap());
    let member = &world.app.member.token;
    let request = Request::get(path).header("authorization", format!("Bearer {member}"));
    let reply = world
        .app
        .router
        .clone()
        .oneshot(request.body(Body::empty()).unwrap());
    let body = reply.await.unwrap().into_body();
    let kept = to_bytes(body, 1 << 20).await.unwrap();
    let kept = image::load_from_memory(&kept).unwrap();
    assert_eq!((kept.width(), kept.height()), (256, 128));
}

#[tokio::test]
async fn a_name_the_space_has_as_well_changes_nobodys_text() {
    let world = World::start("app-emoji-name").await;
    let member = &world.app.member.token;
    let own = world.own_emoji("party").await;
    world.person_says(member, "me :party:").await;
    let path = format!("/channels/{}/messages", world.general);
    assert_eq!(world.get(&path).await[0]["content"], "me :party:");
    native_emoji(&world, "party").await;
    let theirs = world.get(&shelf(&world)).await[0].clone();
    let shown = world.get(&path).await[0]["content"].clone();
    let id = theirs["id"].as_str().unwrap();
    assert_eq!(shown, format!("me <a:party:{id}>").as_str());

    let text = format!("so {}", written(&own));
    let sent = world.say(json!({"content": text})).await;
    assert_eq!(sent["content"], text);
    let listed = &world.native_list(true).await[0];
    assert_eq!(
        listed["bot"],
        json!({"id": world.bot_uuid, "name": "party"})
    );
    let native = listed["name"].as_str().unwrap();
    assert!(
        native.starts_with("party_") && native.len() == 17,
        "{native}"
    );
    assert_eq!(world.newest_native_text().await, format!("so :{native}:"));
    // It keeps showing under a new name.
    let shelf = own_shelf(&world);
    let new = json!({"name": "feast"});
    let own = world.ok("PATCH", &at(&shelf, &own), new).await;
    let text = format!("so {}", written(&own));
    assert_eq!(world.get(&path).await[0]["content"], text);
}

#[tokio::test]
async fn others_neither_write_with_it_nor_change_it_but_join_its_reaction() {
    let world = World::start("app-emoji-others").await;
    let own = world.own_emoji("blob").await;
    let (other, _) = make_bot(&world.app, "other", PLAIN).await;
    let path = at(&own_shelf(&world), &own);
    for method in ["GET", "PATCH", "DELETE"] {
        let body = json!({"name": "mine"});
        let reply = world.call_as(&other, method, &path, body).await;
        assert_eq!(reply.status, 404, "{method} {}", reply.body);
    }
    let messages = format!("/channels/{}/messages", world.general);
    let text = json!({"content": format!("so {}", written(&own))});
    let theirs = world.call_as(&other, "POST", &messages, text).await;
    assert_eq!(theirs.status, 200, "{}", theirs.body);
    let native = world.native_list(true).await[0]["name"].clone();
    let native = native.as_str().unwrap();
    assert!(!world.newest_native_text().await.contains(native));

    let said = world.person_says(&world.app.member.token, "hello").await;
    let message = said["id"].as_str().unwrap();
    let key = format!(":{native}:");
    let member = &world.app.member.token;
    assert_eq!(world.react(member, message, &key).await, 400);
    let reactions = format!("{messages}/{}/reactions", number(message));
    let by_name = format!("{reactions}/blob:{}/@me", own["id"].as_str().unwrap());
    let theirs = world.call_as(&other, "PUT", &by_name, Value::Null).await;
    assert_eq!(theirs.status, 404, "{}", theirs.body);
    world.ok("PUT", &by_name, Value::Null).await;
    // Now it stands there, and anybody may add to it.
    assert!([200, 204].contains(&world.react(member, message, &key).await));
    let theirs = world.call_as(&other, "PUT", &by_name, Value::Null).await;
    assert_eq!(theirs.status, 204, "{}", theirs.body);
    let shown = world.get(&format!("{messages}/{}", number(message))).await;
    let shown = &shown["reactions"][0];
    assert_eq!(
        (&shown["count"], &shown["emoji"]["name"]),
        (&json!(3), &json!("blob"))
    );
}

/// On buttons, menus and in a layout's text, for the bot whose it is and no other.
#[tokio::test]
async fn controls_and_layouts_draw_it_for_its_bot_alone() {
    let world = World::start("app-emoji-controls").await;
    let own = world.own_emoji("blob").await;
    let native = world.native_list(true).await[0]["name"].clone();
    let native = native.as_str().unwrap();
    let emoji = json!({"id": own["id"], "name": "blob"});
    let button = json!({"type": 2, "style": 1, "custom_id": "b", "label": "Go", "emoji": emoji});
    let row = json!({"type": 1, "components": [button]});
    let text = json!({"type": 10, "content": format!("so {}", written(&own))});
    let plain = json!({"content": "x", "components": [row]});
    let layout = json!({"flags": 1 << 15, "components": [text, row]});
    let (other, _) = make_bot(&world.app, "other", PLAIN).await;
    let messages = format!("/channels/{}/messages", world.general);
    let path = format!("/channels/{}/messages", world.general_uuid);
    for (body, places) in [(plain, 1), (layout, 3)] {
        world.say(body.clone()).await;
        let shown = world.member_reads(&path).await[0].clone();
        let drawn = |shown: &Value| {
            let kept = [&shown["components"], &shown["layout"]];
            json!(kept).to_string().matches(native).count()
        };
        assert_eq!(drawn(&shown), places, "{shown}");
        let theirs = world.call_as(&other, "POST", &messages, body).await;
        assert_eq!(theirs.status, 200, "{}", theirs.body);
        let shown = world.member_reads(&path).await[0].clone();
        assert_eq!(drawn(&shown), 0, "{shown}");
    }
}

#[tokio::test]
async fn bots_fill_up_their_own_places_only() {
    let world = World::start("app-emoji-bounds").await;
    let own = world.own_emoji("first").await;
    let (_, other) = make_bot(&world.app, "other", PLAIN).await;
    let fill = async |bot: &str, count: i64| {
        let copy = "INSERT INTO custom_emoji (id, name, sha256, created_at, bot_id, bot_name)
                    SELECT ?, ?, sha256, 1, ?, ? FROM custom_emoji LIMIT 1";
        let bot = Uuid::parse_str(bot).unwrap();
        for _ in 0..count {
            let id = Uuid::now_v7();
            let name = id.simple().to_string();
            let row = sqlx::query(copy).bind(id).bind(&name).bind(bot).bind(&name);
            row.execute(&world.app.pool).await.unwrap();
        }
    };
    fill(&world.bot_uuid, 299).await;
    let shelf = own_shelf(&world);
    world
        .refused(("POST", &shelf), still("more"), 400, 30008)
        .await;
    native_emoji(&world, "party").await;
    world.ok("DELETE", &at(&shelf, &own), Value::Null).await;
    world.own_emoji("again").await;
    world
        .ok(
            "DELETE",
            &at(&shelf, &world.get(&shelf).await["items"][0]),
            Value::Null,
        )
        .await;
    fill(&other, 701).await;
    world
        .refused(("POST", &shelf), still("more"), 400, 30008)
        .await;
    native_emoji(&world, "feast").await;
}

/// The right to manage emoji covers these too, and they go with their bot.
#[tokio::test]
async fn people_who_manage_emoji_delete_them_and_so_does_the_bots_leaving() {
    for way in ["removed", "deleted", "leaves"] {
        let world = World::start(&format!("app-emoji-{way}")).await;
        world.own_emoji("one").await;
        world.own_emoji("two").await;
        native_emoji(&world, "party").await;
        let (admin, member) = (&world.app.admin.token, &world.app.member.token);
        let first = world.native_list(true).await[0]["id"].clone();
        let path = format!("/emoji/{}", first.as_str().unwrap());
        let rename = Some(json!({"name": "mine"}));
        let renamed = world.app.call("PATCH", &path, admin, rename).await;
        assert_eq!(renamed.0, 404, "{}", renamed.1);
        assert_eq!(world.app.call("DELETE", &path, member, None).await.0, 403);
        assert_eq!(world.app.call("DELETE", &path, admin, None).await.0, 204);
        assert_eq!(world.native_list(true).await.len(), 1);

        match way {
            "removed" => {
                let path = format!("/members/{}/removal", world.bot_uuid);
                let gone = world.app.call("PUT", &path, admin, Some(json!({}))).await;
                assert!(gone.0.is_success(), "{}", gone.1);
            }
            "deleted" => {
                let bot = Uuid::parse_str(&world.bot_uuid).unwrap();
                let bot = slimm_server::ids::UserId(bot);
                world.app.store.delete_account(bot).await.unwrap();
            }
            _ => {
                let path = format!("/users/@me/guilds/{}", world.guild);
                world.ok("DELETE", &path, Value::Null).await;
            }
        }
        assert_eq!(world.native_list(true).await, Vec::<Value>::new(), "{way}");
        assert_eq!(world.native_list(false).await.len(), 1, "{way}");
        let unused = "SELECT COUNT(*) FROM attachments a
                      WHERE NOT EXISTS (SELECT 1 FROM custom_emoji e WHERE e.sha256 = a.sha256)";
        let unused: i64 = sqlx::query_scalar(unused)
            .fetch_one(&world.app.pool)
            .await
            .unwrap();
        assert_eq!(unused, 1, "the sweep of unused files takes the picture");
    }
}

/// The unique index would refuse it as well, but as a fault of the server's.
#[tokio::test]
async fn a_new_name_may_not_be_one_the_bot_uses() {
    let world = World::start("app-emoji-rename").await;
    let own = world.own_emoji("blob").await;
    world.own_emoji("drop").await;
    let path = at(&own_shelf(&world), &own);
    let new = json!({"name": "drop"});
    let said = world.refused(("PATCH", &path), new, 400, 50035).await;
    assert!(said["errors"]["name"].is_object(), "{said}");
    world.ok("PATCH", &path, json!({"name": "blob"})).await;
}

#[tokio::test]
async fn nobody_stamps_a_screen_with_it() {
    let world = World::start("app-emoji-stamp").await;
    world.own_emoji("blob").await;
    native_emoji(&world, "party").await;
    let native = world.native_list(true).await[0]["name"].clone();
    let path = format!("/channels/{}/voice/screen-stamps", world.general_uuid);
    let member = &world.app.member.token;
    let refusal = async |name: &str| {
        let stamp = json!({"id": Uuid::now_v7(), "target_user_id": world.app.admin.id.to_string(),
            "x": 0.5, "y": 0.5, "size": 0.1, "emoji": format!(":{name}:")});
        let (_, said) = world.app.call("POST", &path, member, Some(stamp)).await;
        said["error"].as_str().unwrap().to_owned()
    };
    let unusable = "that is not a usable emoji";
    assert_eq!(refusal(native.as_str().unwrap()).await, unusable);
    assert_ne!(refusal("party").await, unusable);
}

/// Old messages keep the name when the bot is gone, and must not show another picture then.
#[tokio::test]
async fn the_space_never_takes_a_name_a_bots_emoji_had() {
    let world = World::start("app-emoji-kept-name").await;
    let own = world.own_emoji("blob").await;
    native_emoji(&world, "party").await;
    let native = world.native_list(true).await[0]["name"].clone();
    let path = at(&own_shelf(&world), &own);
    world.ok("DELETE", &path, Value::Null).await;
    let party = world.native_list(false).await[0]["id"].clone();
    let path = format!("/emoji/{}", party.as_str().unwrap());
    let admin = &world.app.admin.token;
    let body = Some(json!({"name": native}));
    let (status, said) = world.app.call("PATCH", &path, admin, body).await;
    assert_eq!(
        (status.as_u16(), &said["code"]),
        (409, &json!("name_taken"))
    );
}
