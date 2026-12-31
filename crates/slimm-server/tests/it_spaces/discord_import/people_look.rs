// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How somebody looks who was copied and is not here: as what they are, and with the roles they
//! had, which give them nothing.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::Options;
use slimm_server::ids::RoleId;
use uuid::Uuid;

use super::api::{ask, owner};
use super::world::{Side, linked};

pub fn small() -> Spec {
    Spec {
        messages: 1500,
        people: 40,
        ..Spec::default()
    }
}

pub async fn profile(side: &Side, account: Uuid) -> Value {
    let path = format!("/users/{account}");
    let token = owner(side).await;
    let (status, shown) = ask(side, &token, ("GET", &path), Value::Null).await;
    assert_eq!(status, StatusCode::OK, "{shown}");
    shown
}

/// A bot nobody lists any more, whose one message answered somebody and so came through a
/// webhook with the bot's own number.
pub fn with_a_bot_that_left(side: &Side) -> u64 {
    let world = side.fake.world();
    let bot = world.people.webhook_id(77);
    let general = &world.channels[6];
    let said = side.fake.visible(general)[30];
    side.fake.change(
        said,
        json!({
            "type": 20, "webhook_id": bot.to_string(), "content": "pong",
            "author": { "id": bot.to_string(), "username": "helper", "discriminator": "1234",
                        "avatar": null, "bot": true },
            "interaction_metadata": { "id": "5", "type": 2 },
        }),
    );
    bot
}

#[tokio::test(flavor = "multi_thread")]
async fn a_webhook_looks_like_one_and_a_bot_that_answered_like_a_bot() {
    let side = Side::new("import-look-kinds", small()).await;
    side.with_keeper().await;
    let gone_bot = with_a_bot_that_left(&side);
    side.copy(Options::default()).await;
    let people = side.fake.world().people;
    for (who, expected) in [
        (people.webhook_id(0), (false, true)),
        (people.id(2), (true, false)),
        (gone_bot, (true, false)),
        (people.id(5), (false, false)),
    ] {
        let shown = profile(&side, side.id(Kind::User, who).await).await;
        let kind = (shown["is_bot"] == true, shown["is_webhook"] == true);
        assert_eq!(kind, expected, "{shown}");
        assert_eq!(shown["is_imported"], true);
    }
}

fn names(shown: &Value) -> Vec<&str> {
    let roles = shown["copied_roles"].as_array();
    let names = roles.into_iter().flatten().map(|role| &role["name"]);
    names.map(|name| name.as_str().unwrap()).collect()
}

async fn changed(side: &Side, sql: &'static str, role: RoleId) {
    let done = sqlx::query(sql).bind(role).execute(&side.pool).await;
    assert_eq!(done.unwrap().rows_affected(), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_webhook_has_no_picture_beside_those_of_its_posts() {
    let side = Side::new("import-look-hook-picture", small()).await;
    side.with_keeper().await;
    side.copy(Options::default()).await;
    let people = side.fake.world().people;
    let hook = side.id(Kind::User, people.webhook_id(0)).await;
    let person = side.id(Kind::User, people.id(5)).await;
    // As after a post that had one.
    sqlx::query("UPDATE users SET avatar_updated_at = 7 WHERE id = ?")
        .bind(hook)
        .execute(&side.pool)
        .await
        .unwrap();
    let media = &side.state.media;
    let face = media.read_avatar(&person.to_string()).await.unwrap();
    let written = media.write_avatar(&hook.to_string(), face).await;
    written.unwrap();

    let token = owner(&side).await;
    for (who, has_one) in [(hook, false), (person, true)] {
        let shown = profile(&side, who).await;
        assert_eq!(shown["avatar_updated_at"].is_i64(), has_one, "{shown}");
        let path = format!("/users/{who}/avatar");
        let (status, _) = ask(&side, &token, ("GET", &path), Value::Null).await;
        assert_eq!(status == StatusCode::OK, has_one, "{status}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn roles_somebody_had_are_shown_and_give_them_nothing() {
    let side = Side::new("import-look-roles", small()).await;
    side.with_keeper().await;
    let world = side.fake.world();
    let (person, joined) = (world.people.id(5), world.people.id(9));
    for who in [person, joined] {
        side.fake
            .set_member_roles(who, &[world.roles[5], world.roles[1]]);
    }
    let member = linked(&side, "robin", joined).await;
    side.fake.set_role_colour(world.roles[1], 0xFF_0000);
    side.copy(Options::default()).await;

    let account = side.id(Kind::User, person).await;
    let shown = profile(&side, account).await;
    assert_eq!(names(&shown), ["Moderator", "Role 5"], "the highest first");
    assert_eq!(shown["copied_roles"][0]["color"], 6);
    assert_eq!(shown["copied_roles"][0]["color_rgb"], 0xFF_0000);
    for nothing in ["roles", "role_ids", "role_colors", "role_colors_rgb"] {
        assert_eq!(shown[nothing], json!([]), "{nothing}");
    }
    assert!(shown["hoisted_role_id"].is_null() && shown["top_role_position"].is_null());
    let held =
        "SELECT COUNT(*) FROM member_roles r JOIN imported_people p ON p.user_id = r.user_id";
    assert_eq!(side.count(held).await, 0);
    let (_, members) = ask(&side, &owner(&side).await, ("GET", "/members"), Value::Null).await;
    assert!(!members.to_string().contains(&account.to_string()));

    // Who came has roles like anybody else, and nothing twice.
    let own = profile(&side, member.0).await;
    assert!(!own["roles"].as_array().unwrap().is_empty());
    assert!(own.get("copied_roles").is_none(), "{own}");

    // They follow what becomes of the roles here.
    let first = RoleId(side.id(Kind::Role, world.roles[1]).await);
    let second = RoleId(side.id(Kind::Role, world.roles[5]).await);
    changed(
        &side,
        "UPDATE roles SET name = 'Crew', color = 3, color_rgb = NULL WHERE id = ?",
        first,
    )
    .await;
    changed(
        &side,
        "UPDATE roles SET position = 1000 WHERE id = ?",
        second,
    )
    .await;
    let shown = profile(&side, account).await;
    assert_eq!(names(&shown), ["Role 5", "Crew"]);
    assert_eq!(shown["copied_roles"][1]["color"], 3);
    assert_eq!(
        shown["copied_roles"][1].get("color_rgb"),
        Some(&Value::Null)
    );
    changed(&side, "DELETE FROM roles WHERE id = ?", second).await;
    assert_eq!(names(&profile(&side, account).await), ["Crew"]);

    // Nor does it show what somebody was who was banned.
    for (is_banned, expected) in [(true, vec![]), (false, vec!["Crew"])] {
        sqlx::query("UPDATE imported_people SET is_banned = ? WHERE user_id = ?")
            .bind(is_banned)
            .bind(account)
            .execute(&side.pool)
            .await
            .unwrap();
        assert_eq!(names(&profile(&side, account).await), expected);
    }

    // Somebody whose name is hidden is not given away by their roles.
    sqlx::query("INSERT INTO server_meta (key, value) VALUES ('imported_people_shown', '0')")
        .execute(&side.pool)
        .await
        .unwrap();
    assert!(names(&profile(&side, account).await).is_empty());
}
