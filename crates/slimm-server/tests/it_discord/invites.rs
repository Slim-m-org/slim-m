// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Invites, whose code is a credential here.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use super::channel_edit::KEEPER;
use super::hidden::hide;
use super::socket::{EVERYTHING, Live};
use super::world::{PLAIN, World, make_bot, number};

const INVITER: i64 = PLAIN | Permissions::CREATE_INVITE.bits();
/// Who sees everybody's codes.
const HOST: i64 = KEEPER | Permissions::CREATE_INVITE.bits();

impl World {
    fn general_invites(&self) -> String {
        format!("/channels/{}/invites", self.general)
    }

    fn guild_invites(&self) -> String {
        format!("/guilds/{}/invites", self.guild)
    }

    async fn invites_somebody(&self, terms: Value) -> Value {
        self.ok("POST", &self.general_invites(), terms).await
    }

    async fn member_redeems(&self, invite: &Value) -> StatusCode {
        let path = format!("/invites/{}/redeem", invite["code"].as_str().unwrap());
        let member = &self.app.member.token;
        self.app.call("POST", &path, member, None).await.0
    }
}

fn codes(list: &Value) -> Vec<&str> {
    let all = list.as_array().unwrap().iter();
    all.map(|one| one["code"].as_str().unwrap()).collect()
}

fn address(invite: &Value) -> String {
    format!("/invites/{}", invite["code"].as_str().unwrap())
}

#[tokio::test]
async fn an_invite_is_made_read_listed_and_ended() {
    let world = World::with("invite-life", HOST).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let made = world
        .invites_somebody(json!({"max_age": "3600", "max_uses": 5}))
        .await;
    assert_eq!(
        (
            &made["max_age"],
            &made["max_uses"],
            &made["uses"],
            &made["temporary"]
        ),
        (&json!(3600), &json!(5), &json!(0), &json!(false))
    );
    assert_eq!(made["channel"]["id"], world.general);
    assert_eq!(made["guild"]["id"], world.guild);
    let told = live.next("INVITE_CREATE").await;
    assert_eq!(
        (
            &told["code"],
            &told["channel_id"],
            &told["guild_id"],
            &told["max_uses"]
        ),
        (
            &made["code"],
            &json!(world.general),
            &json!(world.guild),
            &json!(5)
        )
    );
    assert_eq!(told["inviter"], made["inviter"]);

    let read = world
        .get(&format!("{}?with_counts=true", address(&made)))
        .await;
    assert_eq!(read["code"], made["code"]);
    assert!(read["approximate_member_count"].as_i64().unwrap() >= 3);
    assert!(
        read.get("uses").is_none(),
        "that is for its managers: {read}"
    );
    for list in [world.general_invites(), world.guild_invites()] {
        assert_eq!(
            codes(&world.get(&list).await),
            [made["code"].as_str().unwrap()]
        );
    }

    let ended = world.ok("DELETE", &address(&made), Value::Null).await;
    assert_eq!(ended["code"], made["code"]);
    let told = live.next("INVITE_DELETE").await;
    assert_eq!(
        told,
        json!({"code": made["code"], "channel_id": world.general, "guild_id": world.guild})
    );
    for method in ["GET", "DELETE"] {
        world
            .refused((method, &address(&made)), Value::Null, 404, 10006)
            .await;
    }
    assert_eq!(world.get(&world.guild_invites()).await, json!([]));
}

#[tokio::test]
async fn an_invite_lasts_a_day_unless_told_otherwise() {
    let world = World::with("invite-terms", HOST).await;
    let plain = world.invites_somebody(json!({})).await;
    assert_eq!(
        (&plain["max_age"], &plain["max_uses"]),
        (&json!(86_400), &json!(0))
    );
    assert!(plain["expires_at"].is_string());
    let forever = world.invites_somebody(json!({"max_age": 0})).await;
    assert_eq!(
        (&forever["max_age"], &forever["expires_at"]),
        (&json!(0), &Value::Null)
    );
    // As there, only one that never ends is handed out twice, and not to who wants their own.
    let again = world.invites_somebody(json!({"max_age": 0})).await;
    assert_eq!(again["code"], forever["code"]);
    let own = world
        .invites_somebody(json!({"max_age": 0, "unique": true}))
        .await;
    assert_ne!(own["code"], forever["code"]);
    let other = world.make_channel(json!({"name": "elsewhere"})).await;
    let path = format!("/channels/{}/invites", other["id"].as_str().unwrap());
    let there = world.ok("POST", &path, json!({"max_age": 0})).await;
    assert_eq!(there["channel"]["id"], other["id"]);
    assert_ne!(there["code"], forever["code"]);
    for wrong in [
        json!({"max_age": 604_801}),
        json!({"max_uses": 101}),
        json!({"max_uses": -1}),
    ] {
        world
            .refused(("POST", &world.general_invites()), wrong, 400, 50035)
            .await;
    }
}

#[tokio::test]
async fn an_invite_that_is_used_up_is_gone_before_the_person_is_there() {
    let world = World::with("invite-spent", HOST).await;
    let made = world.invites_somebody(json!({"max_uses": 1})).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    assert_eq!(world.member_redeems(&made).await, StatusCode::NO_CONTENT);
    let mut order = Vec::new();
    while order.len() < 2 {
        let frame = live.frame().await.unwrap();
        let name = frame["t"].as_str().unwrap_or_default().to_owned();
        if ["INVITE_DELETE", "GUILD_MEMBER_ADD"].contains(&name.as_str()) {
            order.push(name);
        }
    }
    assert_eq!(order, ["INVITE_DELETE", "GUILD_MEMBER_ADD"]);
    assert_eq!(world.get(&world.guild_invites()).await, json!([]));
}

#[tokio::test]
async fn an_invite_may_give_a_role_the_bot_could_give() {
    let world = World::with("invite-role", HOST).await;
    let path = format!("/guilds/{}/roles", world.guild);
    let role = world.ok("POST", &path, json!({"name": "Guest"})).await;
    let made = world
        .invites_somebody(json!({"role_ids": [role["id"]]}))
        .await;
    assert_eq!(made["roles"][0]["id"], role["id"]);
    let two = json!({"role_ids": [role["id"], world.guild]});
    world
        .refused(("POST", &world.general_invites()), two, 400, 50035)
        .await;
}

#[tokio::test]
async fn another_persons_code_is_shown_only_to_who_may_see_it() {
    let world = World::with("invite-rights", PLAIN).await;
    let admin = &world.app.admin.token;
    let mut live = Live::start(&world, EVERYTHING).await;
    let secret = world
        .native(admin, "POST", "/invites", json!({"max_uses": 1}))
        .await;
    for asked in [world.guild_invites(), world.general_invites()] {
        world
            .refused(("GET", &asked), Value::Null, 403, 50013)
            .await;
    }
    world
        .refused(("POST", &world.general_invites()), json!({}), 403, 50013)
        .await;
    // Whoever cannot end an invite does not hear that there is one.
    world
        .refused(("DELETE", &address(&secret)), Value::Null, 404, 10006)
        .await;
    world
        .refused(("DELETE", "/invites/nosuchcode"), Value::Null, 404, 10006)
        .await;

    let (inviter, _) = make_bot(&world.app, "inviter", INVITER).await;
    let own = world
        .call_as(&inviter, "POST", &world.general_invites(), json!({}))
        .await;
    assert_eq!(own.status, StatusCode::OK, "{}", own.body);
    let asked = world
        .call_as(&inviter, "GET", &world.guild_invites(), Value::Null)
        .await;
    assert_eq!(asked.body["code"], 50013);
    let ended = world
        .call_as(&inviter, "DELETE", &address(&own.body), Value::Null)
        .await;
    assert_eq!(ended.status, StatusCode::OK);
    let ended = world
        .call_as(&inviter, "DELETE", &address(&secret), Value::Null)
        .await;
    assert_eq!(ended.body["code"], 10006);

    // Neither the people's code nor the other bot's was told to the one without the right.
    world.say(json!({"content": "after"})).await;
    loop {
        let frame = live.frame().await.unwrap();
        let name = frame["t"].as_str().unwrap_or_default();
        assert!(!name.starts_with("INVITE_"), "{frame}");
        if name == "MESSAGE_CREATE" {
            break;
        }
    }
}

#[tokio::test]
async fn an_invite_never_names_a_channel_the_bot_does_not_see() {
    let world = World::with("invite-hidden", 0).await;
    world.give_everyone(HOST).await;
    let staff = world.app.create_channel("staff").await;
    let admin = &world.app.admin.token;
    hide(&world, &staff).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let body = json!({"channel_id": staff});
    let made = world.native(admin, "POST", "/invites", body).await;
    let unseen = number(&staff);
    let told = live.next("INVITE_CREATE").await;
    assert_eq!(told["channel_id"], world.general, "{told}");
    for shown in [
        world.get(&address(&made)).await,
        world.get(&world.guild_invites()).await,
    ] {
        assert!(!shown.to_string().contains(&unseen), "{shown}");
    }
    let path = format!("/channels/{unseen}/invites");
    for method in ["GET", "POST"] {
        world.refused((method, &path), json!({}), 403, 50001).await;
    }
    // Nor does the native list, or making one for it.
    let list = world.member_reads("/invites").await;
    assert_eq!(list[0]["channel_id"], Value::Null, "{list}");
    let member = &world.app.member.token;
    let body = json!({"channel_id": staff});
    let made = world.app.call("POST", "/invites", member, Some(body)).await;
    assert_eq!(made.0, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn a_ban_ends_the_persons_invites_and_says_so() {
    let world = World::with("invite-ban", HOST | Permissions::BAN_MEMBERS.bits()).await;
    let made = world
        .native(&world.app.admin.token, "POST", "/invites", json!({}))
        .await;
    let row = sqlx::query("UPDATE invites SET created_by = ? WHERE code = ?")
        .bind(world.app.member.id)
        .bind(made["code"].as_str().unwrap());
    assert_eq!(
        row.execute(&world.app.pool).await.unwrap().rows_affected(),
        1
    );
    let mut live = Live::start(&world, EVERYTHING).await;
    let removal = format!("/members/{}/removal", world.app.member.id);
    let admin = &world.app.admin.token;
    // They go on working after a kick, so nothing is told of them.
    world
        .native(admin, "PUT", &removal, json!({"may_return": true}))
        .await;
    live.next("GUILD_MEMBER_REMOVE").await;
    assert!(!live.until_quiet().await.contains(&"INVITE_DELETE".into()));
    world.native(admin, "PUT", &removal, json!({})).await;
    let told = live.next("INVITE_DELETE").await;
    assert_eq!(told["code"], made["code"]);
}
