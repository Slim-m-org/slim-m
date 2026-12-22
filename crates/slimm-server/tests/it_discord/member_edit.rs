// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Names, roles and timeouts, each only on people the bot stands above.

use serde_json::{Value, json};
use slimm_discord::time;
use slimm_server::permissions::Permissions;

use super::world::{PLAIN, World, make_bot, now_ms, number};

pub const MODERATOR: i64 = PLAIN
    | Permissions::KICK_MEMBERS.bits()
    | Permissions::BAN_MEMBERS.bits()
    | Permissions::MANAGE_ROLES.bits()
    | Permissions::CHANGE_NICKNAME.bits();

impl World {
    pub fn member_path(&self) -> String {
        format!("/guilds/{}/members/{}", self.guild, self.member_number())
    }

    /// The newest lines of the moderation log, as the owner reads them.
    pub async fn moderation_log(&self) -> Vec<Value> {
        let log = self
            .native(
                &self.app.admin.token,
                "GET",
                "/reports/history",
                Value::Null,
            )
            .await;
        log["entries"]
            .as_array()
            .or(log.as_array())
            .cloned()
            .unwrap_or_else(|| panic!("no log in {log}"))
    }

    /// A role above the bot's own and one below it, both without any rights.
    async fn roles_around_the_bot(&self) -> (String, String) {
        let below = self.app.create_role("Below", 0).await;
        let above = self.app.create_role("Above", 0).await;
        let admin = &self.app.admin.token;
        let roles = self.native(admin, "GET", "/roles", Value::Null).await;
        let ids = |keep: &dyn Fn(&Value) -> bool| -> Vec<Value> {
            let all = roles.as_array().unwrap().iter();
            all.filter(|role| keep(role))
                .map(|role| role["id"].clone())
                .collect()
        };
        let others = ids(&|role| role["is_everyone"] == false && role["id"] != json!(above));
        let mut order = vec![json!(above)];
        order.extend(others);
        self.native(admin, "PATCH", "/roles/reorder", json!({"role_ids": order}))
            .await;
        (above, below)
    }
}

#[tokio::test]
async fn a_member_is_named_and_named_back() {
    let world = World::with("nick", MODERATOR).await;
    let path = world.member_path();
    let named = world.ok("PATCH", &path, json!({"nick": "Goblin"})).await;
    assert_eq!(
        (&named["nick"], &named["user"]["username"]),
        (&json!("Goblin"), &json!("member"))
    );
    let back = world.ok("PATCH", &path, json!({"nick": null})).await;
    assert_eq!(back["nick"], Value::Null);
    let long = json!({"nick": "x".repeat(33)});
    world.refused(("PATCH", &path), long, 400, 50035).await;

    let own = format!("/guilds/{}/members/@me", world.guild);
    let named = world.ok("PATCH", &own, json!({"nick": "Helper"})).await;
    assert_eq!(named["nick"], "Helper");
    let request = axum::http::Request::patch(format!("/api/v10{own}/nick"))
        .header("authorization", format!("Bot {}", world.bot))
        .body(axum::body::Body::from(json!({"nick": "Again"}).to_string()));
    assert_eq!(
        world.raw(request.unwrap()).await.body,
        json!({"nick": "Again"})
    );
}

#[tokio::test]
async fn a_timeout_has_an_end_and_a_reason_and_can_be_lifted() {
    let world = World::with("silence", MODERATOR).await;
    let path = world.member_path();
    let until = now_ms() + 600_000;
    let body = json!({"communication_disabled_until": time::iso(until)});
    let reply = world
        .call_because(("PATCH", &path), body, "Too%20loud")
        .await;
    let said = reply.body["communication_disabled_until"].as_str().unwrap();
    assert!((time::parse(said).unwrap() - until).abs() < 2_000, "{said}");
    let log = world.moderation_log().await;
    assert!(
        log.iter().any(|line| line["reason"] == "Too loud"),
        "{log:?}"
    );

    let lifted = world
        .ok(
            "PATCH",
            &path,
            json!({"communication_disabled_until": null}),
        )
        .await;
    assert_eq!(lifted["communication_disabled_until"], Value::Null);
    for (bad, code) in [
        (time::iso(until + 30 * 86_400_000), 50035),
        ("soon".to_owned(), 50035),
    ] {
        let body = json!({"communication_disabled_until": bad});
        world.refused(("PATCH", &path), body, 400, code).await;
    }
}

#[tokio::test]
async fn roles_are_given_taken_and_replaced() {
    let world = World::with("give-roles", MODERATOR).await;
    let (above, below) = world.roles_around_the_bot().await;
    let other = number(&world.app.create_role("Other", 0).await);
    let (above, below) = (number(&above), number(&below));
    let path = world.member_path();
    let roles_now = async || world.get(&path).await["roles"].clone();

    let one = |role: &str| format!("{path}/roles/{role}");
    world.ok("PUT", &one(&below), Value::Null).await;
    assert_eq!(roles_now().await, json!([below]));
    let swapped = world.ok("PATCH", &path, json!({"roles": [other]})).await;
    assert_eq!(swapped["roles"], json!([other]));
    world.ok("DELETE", &one(&other), Value::Null).await;
    assert_eq!(roles_now().await, json!([]));

    world
        .refused(("PUT", &one(&above)), Value::Null, 403, 50013)
        .await;
    world
        .refused(("PUT", &one("123")), Value::Null, 404, 10011)
        .await;
    world
        .refused(("PUT", &one(&world.guild)), Value::Null, 400, 50028)
        .await;
    let body = json!({"roles": [above]});
    world.refused(("PATCH", &path), body, 403, 50013).await;
    let own = format!("/guilds/{}/members/{}", world.guild, world.bot_id);
    let mine = world.get(&own).await["roles"][0]
        .as_str()
        .unwrap()
        .to_owned();
    world
        .refused(("PUT", &one(&mine)), Value::Null, 400, 50028)
        .await;
}

#[tokio::test]
async fn nobody_acts_on_someone_who_stands_as_high_or_without_the_right() {
    let world = World::with("ladder", MODERATOR).await;
    let (above, _) = world.roles_around_the_bot().await;
    let path = world.member_path();
    let admin = &world.app.admin.token;
    let give = format!("/members/{}/roles/{above}", world.app.member.id);
    world.native(admin, "PUT", &give, Value::Null).await;
    let until = json!({"communication_disabled_until": time::iso(now_ms() + 60_000)});
    for body in [json!({"nick": "No"}), until.clone()] {
        world.refused(("PATCH", &path), body, 403, 50013).await;
    }
    let owner = number(&world.app.admin.id.to_string());
    let owner = format!("/guilds/{}/members/{owner}", world.guild);
    world
        .refused(("PATCH", &owner), until.clone(), 403, 50013)
        .await;

    world.native(admin, "DELETE", &give, Value::Null).await;
    let (plain, _) = make_bot(&world.app, "plain", PLAIN).await;
    let reply = world.call_as(&plain, "PATCH", &path, until).await;
    assert_eq!(
        (reply.status.as_u16(), &reply.body["code"]),
        (403, &json!(50013))
    );
}

#[tokio::test]
async fn somebody_who_is_not_here_is_said_to_be_unknown() {
    let world = World::with("nobody", MODERATOR).await;
    let path = format!("/guilds/{}/members/123", world.guild);
    world
        .refused(("PATCH", &path), json!({"nick": "x"}), 404, 10013)
        .await;
    let removal = format!("/members/{}/removal", world.app.member.id);
    world
        .native(&world.app.admin.token, "PUT", &removal, json!({}))
        .await;
    world
        .refused(
            ("PATCH", &world.member_path()),
            json!({"nick": "x"}),
            404,
            10007,
        )
        .await;
}
