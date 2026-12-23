// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who may start a private thread, how many, and what having started one gives.

use serde_json::{Value, json};
use slimm_server::ids::UserId;
use slimm_server::permissions::Permissions;
use uuid::Uuid;

use super::private_threads::{Desk, id};
use crate::support::app::{Account, register_account};

const VIEW: i64 = Permissions::VIEW_CHANNEL.bits();
const SEND: i64 = Permissions::SEND_MESSAGES.bits();
const STARTS: i64 = Permissions::MANAGE_CHANNELS.bits() | Permissions::MANAGE_ROLES.bits();

impl Desk {
    async fn bot(&self, permissions: i64) -> (String, UserId) {
        let admin = &self.app.admin.token;
        let body = json!({"username": "helper", "permissions": permissions});
        let (status, made) = self.ask(admin, "POST", "/bots", Some(body)).await;
        assert!(status < 300, "{made}");
        let user = made["bot"]["user_id"].as_str().unwrap();
        let user = UserId(Uuid::parse_str(user).unwrap());
        (made["token"].as_str().unwrap().to_owned(), user)
    }

    /// Threads as they are after a while, without asking for each.
    async fn add_threads(&self, count: usize, under: &str, by: UserId) {
        let mut tx = self.app.pool.begin().await.unwrap();
        for n in 0..count {
            let thread = Uuid::now_v7();
            let row = "INSERT INTO channels (id, name, kind, position, created_at, private_under)
                       VALUES (?, ?, 'text', 1, 1, ?)";
            let row = sqlx::query(row).bind(thread).bind(format!("t{n}"));
            row.bind(id(under)).execute(&mut *tx).await.unwrap();
            let row = "INSERT INTO private_threads (channel_id, made_by) VALUES (?, ?)";
            let row = sqlx::query(row).bind(thread).bind(by);
            row.execute(&mut *tx).await.unwrap();
        }
        tx.commit().await.unwrap();
    }

    async fn refused(&self, who: &Account) -> String {
        let (status, said) = self.start(&who.token, Uuid::now_v7()).await;
        assert_eq!(status, 409, "{said}");
        said.to_string()
    }
}

#[tokio::test]
async fn a_bot_needs_to_write_there_and_a_person_to_manage() {
    let desk = Desk::open("private-rule-bot").await;
    let member = &desk.app.member;
    assert_eq!(desk.start(&member.token, Uuid::now_v7()).await.0, 403);
    let (token, bot) = desk.bot(VIEW | SEND).await;
    let (status, made) = desk.start(&token, Uuid::now_v7()).await;
    assert_eq!(status, 200, "{made}");
    desk.above(bot, 0, SEND).await;
    assert_eq!(desk.start(&token, Uuid::now_v7()).await.0, 403);
    desk.above(bot, 0, VIEW).await;
    assert_eq!(desk.start(&token, Uuid::now_v7()).await.0, 403);
}

#[tokio::test]
async fn who_manages_channels_always_sees_what_a_bot_started() {
    let desk = Desk::open("private-rule-seen").await;
    let role = desk
        .app
        .create_role("keepers", Permissions::MANAGE_CHANNELS.bits())
        .await;
    let keeper = register_account(&desk.app.store, "keeper").await;
    let path = format!("/members/{}/roles/{role}", keeper.id);
    let admin = &desk.app.admin.token;
    assert!(desk.ask(admin, "PUT", &path, None).await.0 < 300);
    let (token, _) = desk.bot(VIEW | SEND).await;
    let (_, made) = desk.start(&token, Uuid::now_v7()).await;
    for (who, sees) in [(&keeper, true), (&desk.app.member, false)] {
        let (_, all) = desk.ask(&who.token, "GET", "/channels", None).await;
        let all = all.as_array().unwrap();
        assert_eq!(all.iter().any(|one| one["id"] == made["id"]), sees);
        let messages = format!("/channels/{}/messages", made["id"].as_str().unwrap());
        let read = desk.ask(&who.token, "GET", &messages, None).await.0;
        assert_eq!(read, if sees { 200 } else { 403 });
    }
}

#[tokio::test]
async fn the_id_of_another_accounts_thread_says_nothing_of_it() {
    let desk = Desk::open("private-rule-replay").await;
    let member = &desk.app.member;
    desk.above(member.id, STARTS, 0).await;
    let taken = Uuid::parse_str(&desk.thread).unwrap();
    let (status, said) = desk.start(&member.token, taken).await;
    assert_eq!(status, 409);
    assert!(!said.to_string().contains("ticket"), "{said}");

    let own = Uuid::now_v7();
    assert_eq!(desk.start(&member.token, own).await.0, 200);
    let (token, bot) = desk.bot(VIEW | SEND).await;
    let own = Uuid::now_v7();
    assert_eq!(desk.start(&token, own).await.0, 200);
    let admin = &desk.app.admin.token;
    let out = format!("/channels/{own}/thread-members/{bot}");
    assert_eq!(desk.ask(admin, "DELETE", &out, None).await.0, 204);
    assert_eq!(desk.start(&token, own).await.0, 403, "no longer in it");
}

#[tokio::test]
async fn one_account_starts_only_so_many_until_some_are_locked() {
    let desk = Desk::open("private-rule-maker").await;
    let (admin, member) = (&desk.app.admin, &desk.app.member);
    desk.above(member.id, STARTS, 0).await;
    let elsewhere = desk.app.create_channel("elsewhere").await;
    desk.add_threads(249, &elsewhere, member.id).await;
    let (status, last) = desk.start(&member.token, Uuid::now_v7()).await;
    assert_eq!(status, 200, "{last}");
    let said = desk.refused(member).await;
    assert!(said.contains("not locked"), "{said}");
    assert_eq!(desk.start(&admin.token, Uuid::now_v7()).await.0, 200);
    let lock = format!("/channels/{}/thread-lock", last["id"].as_str().unwrap());
    let shut = Some(json!({"locked": true}));
    assert_eq!(desk.ask(&admin.token, "PUT", &lock, shut).await.0, 204);
    assert_eq!(desk.start(&member.token, Uuid::now_v7()).await.0, 200);
}

#[tokio::test]
async fn the_server_and_a_channel_have_only_so_many() {
    let desk = Desk::open("private-rule-server").await;
    let (admin, member) = (&desk.app.admin, &desk.app.member);
    desk.add_threads(499, &desk.under, member.id).await;
    let said = desk.refused(admin).await;
    assert!(said.contains("the channel has"), "{said}");
    let elsewhere = desk.app.create_channel("elsewhere").await;
    desk.add_threads(1500, &elsewhere, member.id).await;
    let path = format!("/channels/{}", desk.thread);
    assert_eq!(desk.ask(&admin.token, "DELETE", &path, None).await.0, 204);
    assert_eq!(desk.start(&admin.token, Uuid::now_v7()).await.0, 200);
    let third = desk.app.create_channel("third").await;
    let path = format!("/channels/{third}/private-threads");
    let body = json!({"id": Uuid::now_v7(), "name": "ticket"});
    let (status, said) = desk.ask(&admin.token, "POST", &path, Some(body)).await;
    assert_eq!(status, 409);
    assert!(said.to_string().contains("the server has"), "{said}");
}

#[tokio::test]
async fn having_started_one_gives_its_name_and_nothing_more() {
    let desk = Desk::open("private-rule-name").await;
    let admin = &desk.app.admin.token;
    let (token, bot) = desk.bot(VIEW | SEND).await;
    let (_, made) = desk.start(&token, Uuid::now_v7()).await;
    let path = format!("/channels/{}", made["id"].as_str().unwrap());
    let to = |body: Value| desk.ask(&token, "PATCH", &path, Some(body));
    let (status, named) = to(json!({"name": "ticket-of-mia"})).await;
    assert_eq!((status, &named["name"]), (200, &json!("ticket-of-mia")));
    for more in [
        json!({"topic": "x"}),
        json!({"slow_mode_seconds": 5}),
        json!({"default_notification": "nothing"}),
        json!({"join_muted": false}),
        json!({"creates_rooms": false}),
        json!({"user_limit": 0}),
        json!({"canvas_enabled": false}),
        json!({"voice_enabled": false}),
        json!({"discard_canvas": false}),
    ] {
        assert_eq!(to(more.clone()).await.0, 403, "{more}");
        let mut with_name = more;
        with_name["name"] = json!("other");
        assert_eq!(to(with_name).await.0, 403);
    }
    assert_eq!(desk.ask(&token, "DELETE", &path, None).await.0, 403);
    let lock = format!("{path}/thread-lock");
    let shut = || Some(json!({"locked": true}));
    assert_eq!(desk.ask(&token, "PUT", &lock, shut()).await.0, 403);
    // Neither another thread, nor the channel, nor its own once it is locked or left.
    for other in [&desk.thread, &desk.under] {
        let name = Some(json!({"name": "mine"}));
        let path = format!("/channels/{other}");
        assert_eq!(desk.ask(&token, "PATCH", &path, name).await.0, 403);
    }
    assert_eq!(desk.ask(admin, "PUT", &lock, shut()).await.0, 204);
    assert_eq!(to(json!({"name": "late"})).await.0, 403);
    let open = Some(json!({"locked": false}));
    assert_eq!(desk.ask(admin, "PUT", &lock, open).await.0, 204);
    let out = format!("{path}/thread-members/{bot}");
    assert_eq!(desk.ask(admin, "DELETE", &out, None).await.0, 204);
    assert_eq!(to(json!({"name": "late"})).await.0, 403);
}

#[tokio::test]
async fn the_admin_log_names_maker_channel_and_thread() {
    let desk = Desk::open("private-rule-log").await;
    let (token, bot) = desk.bot(VIEW | SEND).await;
    let (_, made) = desk.start(&token, Uuid::now_v7()).await;
    let row: (UserId, String, String) = sqlx::query_as(
        "SELECT actor_id, target_id, detail FROM admin_audit_log
         WHERE action = 'channel.private_thread' AND actor_id = ?",
    )
    .bind(bot)
    .fetch_one(&desk.app.pool)
    .await
    .unwrap();
    assert_eq!(row.1, made["id"].as_str().unwrap());
    let detail: Value = serde_json::from_str(&row.2).unwrap();
    assert_eq!(detail["params"]["channel_id"], desk.under);
    assert_eq!(detail["name"], "ticket");
}
