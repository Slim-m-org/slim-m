// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `agent_name` on `POST /channels/{id}/messages`: a bot posts under the name of one of its
//! agents, in a thread as anywhere, and every place the message is read in shows that name.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::permissions::Permissions;
use uuid::Uuid;

use crate::support;
use support::app::{TestApp, call, state};
use support::ws::{connect, read_frame_of_type, serve};

pub struct World {
    pub app: TestApp,
    pub bot: String,
    pub bot_id: String,
    pub general: String,
    pub thread: String,
}

pub async fn world(name: &str) -> World {
    let app = TestApp::start(name).await;
    let new = json!({"username": "claude", "display_name": "Claude"});
    let admin = Some(app.admin.token.as_str());
    let (status, made) = call(&app.router, "POST", "/bots", admin, Some(new)).await;
    assert_eq!(status, StatusCode::CREATED, "{made}");
    let general = app.general_channel().await;
    let mut world = World {
        bot: made["token"].as_str().unwrap().to_owned(),
        bot_id: made["bot"]["user_id"].as_str().unwrap().to_owned(),
        thread: String::new(),
        general: general.clone(),
        app,
    };
    let task = world
        .send(&world.app.admin.token, &general, json!({}))
        .await;
    let path = format!("/channels/{general}/messages/{}/thread", id_of(&task));
    let opened = world.ok(&world.bot, "POST", &path, None).await;
    world.thread = id_of(&opened).to_owned();
    world
}

pub fn id_of(value: &Value) -> &str {
    value["id"].as_str().unwrap()
}

impl World {
    pub async fn ok(&self, token: &str, method: &str, path: &str, body: Option<Value>) -> Value {
        let (status, body) = self.app.call(method, path, token, body).await;
        assert!(status.is_success(), "{method} {path}: {status} {body}");
        body
    }

    /// Sends `extra` with an id and a text of its own where it brings none.
    pub async fn try_send(&self, token: &str, channel: &str, extra: Value) -> (StatusCode, Value) {
        let mut body = json!({"id": Uuid::now_v7(), "content": "the task"});
        let all = body.as_object_mut().unwrap();
        all.extend(extra.as_object().unwrap().clone());
        let path = format!("/channels/{channel}/messages");
        self.app.call("POST", &path, token, Some(body)).await
    }

    pub async fn send(&self, token: &str, channel: &str, extra: Value) -> Value {
        let (status, body) = self.try_send(token, channel, extra).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body
    }

    async fn report(&self, agent: &str, content: &str) -> Value {
        let body = json!({"agent_name": agent, "content": content});
        self.send(&self.bot, &self.thread, body).await
    }

    async fn member_gets(&self, path: &str) -> Value {
        let member = &self.app.member.token;
        self.ok(member, "GET", path, None).await
    }
}

/// The message with `id`, wherever it is in an answer.
pub fn found<'a>(answer: &'a Value, id: &str) -> &'a Value {
    let nested = answer["messages"]
        .as_array()
        .or(answer["results"].as_array());
    let list = answer.as_array().or(nested);
    let list = list.unwrap_or_else(|| panic!("no list in {answer}"));
    let one = list.iter().find(|one| one["id"] == id);
    one.unwrap_or_else(|| panic!("no {id} in {answer}"))
}

#[tokio::test]
async fn two_agents_post_in_a_thread_and_stay_the_bot() {
    let w = world("agent-thread").await;
    let sent = [
        w.report("reviewer", "looks fine").await,
        w.report(" code writer ", "done").await,
        w.send(&w.bot, &w.thread, json!({})).await,
    ];
    let names = [json!("reviewer"), json!("code writer"), Value::Null];
    let page = w
        .member_gets(&format!("/channels/{}/messages", w.thread))
        .await;
    for (sent, name) in sent.iter().zip(&names) {
        for read in [sent, found(&page, id_of(sent))] {
            assert_eq!(&read["webhook_username"], name);
            assert_eq!(read["author_id"], w.bot_id.as_str());
            assert_eq!(read["author_display_name"], "Claude");
        }
    }
}

#[tokio::test]
async fn every_way_to_read_a_message_shows_the_agent() {
    let w = world("agent-reads").await;
    let sent = w.report("reviewer", "zebra found").await;
    let (id, thread) = (id_of(&sent), &w.thread);
    let (admin, member) = (&w.app.admin.token, &w.app.member.token);
    let pin = format!("/channels/{thread}/messages/{id}/pin");
    w.ok(admin, "PUT", &pin, None).await;
    let save = format!("/messages/{id}/save");
    w.ok(member, "PUT", &save, None).await;

    for path in [
        format!("/channels/{thread}/pins"),
        "/saved".to_owned(),
        format!("/channels/{thread}/messages/search?q=zebra"),
    ] {
        let answer = w.member_gets(&path).await;
        assert_eq!(found(&answer, id)["webhook_username"], "reviewer", "{path}");
    }
    let one = format!("/channels/{thread}/messages/{id}");
    assert_eq!(w.member_gets(&one).await["webhook_username"], "reviewer");

    let scopes = json!({"scopes": [{"channel_id": thread, "after_seq": 0}]});
    let synced = w.ok(member, "POST", "/sync", Some(scopes)).await;
    let synced = found(&synced["scopes"][0], id);
    assert_eq!(synced["webhook_username"], "reviewer");

    let forward = json!({"forwarded_from_id": id, "content": ""});
    let forward = w.send(member, &w.general, forward).await;
    assert_eq!(forward["forwarded"]["webhook_username"], "reviewer");
    assert_eq!(forward["webhook_username"], Value::Null);
}

#[tokio::test]
async fn an_edit_keeps_the_agent() {
    let w = world("agent-edit").await;
    let sent = w.report("reviewer", "one").await;
    let path = format!("/channels/{}/messages/{}", w.thread, id_of(&sent));
    let edit = Some(json!({"content": "two"}));
    let edited = w.ok(&w.bot, "PATCH", &path, edit).await;
    let read = w.member_gets(&path).await;
    for message in [edited, read] {
        assert_eq!(message["content"], "two");
        assert_eq!(message["webhook_username"], "reviewer");
    }
}

#[tokio::test]
async fn live_frames_carry_the_agent() {
    let w = world("agent-live").await;
    let state = state(w.app.store.clone());
    let ctx = w.app.store.authenticate(&w.app.member.token).await;
    let ctx = ctx.unwrap().unwrap();
    let (ticket, _) = w.app.store.mint_ws_ticket(&ctx).await.unwrap();
    let mut ws = connect(serve(state.clone()).await, &ticket).await;
    let router = slimm_server::http::router(state);

    let path = format!("/channels/{}/messages", w.thread);
    let id = Uuid::now_v7();
    let body = json!({"id": id, "content": "one", "agent_name": "reviewer"});
    let (status, _) = call(&router, "POST", &path, Some(&w.bot), Some(body)).await;
    assert_eq!(status, StatusCode::OK);
    let created = read_frame_of_type(&mut ws, "message.created").await;
    assert_eq!(created["message"]["webhook_username"], "reviewer");

    let (path, body) = (format!("{path}/{id}"), json!({"content": "two"}));
    let (status, _) = call(&router, "PATCH", &path, Some(&w.bot), Some(body)).await;
    assert_eq!(status, StatusCode::OK);
    let edited = read_frame_of_type(&mut ws, "message.edited").await;
    assert_eq!(edited["message"]["webhook_username"], "reviewer");
}

#[tokio::test]
async fn people_and_webhooks_may_not_send_the_field() {
    let w = world("agent-refused").await;
    for (token, name) in [
        (&w.app.member.token, "reviewer"),
        (&w.app.admin.token, "reviewer"),
        (&w.app.member.token, ""),
    ] {
        let body = json!({"agent_name": name});
        let (status, said) = w.try_send(token, &w.general, body).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{said}");
    }
    let null = json!({"agent_name": null});
    w.send(&w.app.member.token, &w.general, null).await;

    let hook = json!({"channel_id": w.general, "label": "alerts"});
    let hook = w
        .ok(&w.app.admin.token, "POST", "/webhooks", Some(hook))
        .await;
    let path = hook["delivery_path"].as_str().unwrap();
    let body = json!({"content": "x", "agent_name": "reviewer"});
    let (status, said) = call(&w.app.router, "POST", path, None, Some(body)).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{said}");
}

#[tokio::test]
async fn an_agent_may_not_look_like_somebody_here() {
    let w = world("agent-names").await;
    let member = w.app.member.id;
    let nickname = json!({"nickname": "Nick Li"});
    let path = format!("/members/{member}/nickname");
    w.ok(&w.app.admin.token, "PUT", &path, Some(nickname)).await;
    let other = json!({"username": "tickets"});
    w.ok(&w.app.admin.token, "POST", "/bots", Some(other)).await;

    for name in [
        "member",
        "M\u{435}mber",
        "adm1n",
        "@Admin",
        "N1ck-L1",
        "Tickets",
    ] {
        let body = json!({"agent_name": name});
        let (status, said) = w.try_send(&w.bot, &w.thread, body).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{name}: {said}");
    }
    for name in ["Claude", "member helper"] {
        assert_eq!(w.report(name, "x").await["webhook_username"], name);
    }
}

#[tokio::test]
async fn an_agent_name_is_held_to_the_rules_of_a_webhook_post() {
    let w = world("agent-rules").await;
    for name in ["x".repeat(65), "a\u{202e}b".into(), "a\nb".into()] {
        let body = json!({"agent_name": name});
        let (status, said) = w.try_send(&w.bot, &w.thread, body).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{name:?}");
        assert!(said.to_string().contains("agent_name"), "{said}");
    }
    let blank = w.report(" ", "x").await;
    assert_eq!(blank["webhook_username"], Value::Null);
}

/// Outside the thread, where a reply reaches those who took part in it, whatever its name.
#[tokio::test]
async fn a_name_pings_nobody() {
    let w = world("agent-pings").await;
    let store = &w.app.store;
    let bot = UserId(w.bot_id.parse().unwrap());
    let everyone = Permissions::MENTION_EVERYONE;
    let role = store.create_role("caller", everyone, false).await.unwrap();
    store.assign_role(bot, role).await.unwrap();

    for (name, content, is_heard) in [
        ("@everyone", "quiet", false),
        ("reviewer", "@everyone loud", true),
    ] {
        let body = json!({"agent_name": name, "content": content});
        let sent = w.send(&w.bot, &w.general, body).await;
        assert_eq!(sent["webhook_username"], name);
        let id = MessageId(id_of(&sent).parse().unwrap());
        let reached = store.mentioned_user_ids(id).await.unwrap();
        assert_eq!(!reached.is_empty(), is_heard, "{name}: {reached:?}");
    }
}

#[tokio::test]
async fn a_retry_keeps_the_first_name_and_repairs_a_lost_one() {
    let w = world("agent-retry").await;
    let id = Uuid::now_v7();
    let send = async |name: Option<&str>| {
        let mut body = json!({"id": id});
        if let Some(name) = name {
            body["agent_name"] = name.into();
        }
        w.send(&w.bot, &w.thread, body).await["webhook_username"].clone()
    };
    let first = Some("reviewer");
    assert_eq!(send(first).await, "reviewer");
    assert_eq!(send(Some("writer")).await, "reviewer");
    assert_eq!(send(None).await, "reviewer");

    sqlx::query("DELETE FROM webhook_message_usernames")
        .execute(&w.app.pool)
        .await
        .unwrap();
    assert_eq!(send(first).await, "reviewer");
    let path = format!("/channels/{}/messages/{id}", w.thread);
    assert_eq!(w.member_gets(&path).await["webhook_username"], "reviewer");
    // Somebody of that name joins between two attempts.
    support::app::register_account(&w.app.store, "reviewer").await;
    assert_eq!(send(first).await, "reviewer");
}

#[tokio::test]
async fn a_second_send_is_no_way_to_somebodys_name() {
    let w = world("agent-second").await;
    let id = Uuid::now_v7();
    w.send(&w.bot, &w.thread, json!({"id": id})).await;
    let path = format!("/channels/{}/messages/{id}", w.thread);
    let body = json!({"id": id, "agent_name": "admin"});
    let again = w.send(&w.bot, &w.thread, body).await;
    for message in [again, w.member_gets(&path).await] {
        assert_eq!(message["webhook_username"], Value::Null);
    }
}

/// The name is no way around what holds for the bot itself.
#[tokio::test]
async fn the_bots_rights_blocks_and_deletion_hold() {
    let w = world("agent-rights").await;
    let (store, member) = (&w.app.store, w.app.member.id);
    let bot = UserId(w.bot_id.parse().unwrap());
    let sent = w.report("reviewer", "gone soon").await;
    let general = ChannelId(w.general.parse().unwrap());

    store.block_user(member, bot).await.unwrap();
    let id = MessageId(id_of(&sent).parse().unwrap());
    let blockers = store.blockers_of(bot).await.unwrap();
    assert!(blockers.contains(&member), "it is the bot one blocks");

    let path = format!("/channels/{}/messages/{}", w.thread, id_of(&sent));
    w.ok(&w.app.admin.token, "DELETE", &path, None).await;
    let left = store.webhook_message_username(id).await.unwrap();
    assert_eq!(left, None, "a deleted message keeps no name");

    let send = Permissions::SEND_MESSAGES;
    let none = Permissions::NONE;
    let denied = store.set_member_overwrite(general, bot, none, send).await;
    denied.unwrap();
    let body = json!({"agent_name": "reviewer"});
    let (status, _) = w.try_send(&w.bot, &w.thread, body).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

/// The names are kept in memory, so every way one comes or goes has to reach them.
#[tokio::test]
async fn a_name_that_comes_or_goes_is_noticed_at_once() {
    let w = world("agent-renames").await;
    let store = &w.app.store;
    let member = &w.app.member.token;
    let ask = |name: &str| {
        let body = json!({"agent_name": name});
        let w = &w;
        async move { w.try_send(&w.bot, &w.general, body).await.0 }
    };
    assert_eq!(ask("Zelda").await, StatusCode::OK);

    let renamed = Some(json!({"display_name": "Zelda"}));
    w.ok(member, "PATCH", "/me", renamed).await;
    assert_eq!(ask("Zelda").await, StatusCode::BAD_REQUEST);
    let renamed = Some(json!({"display_name": "Somebody"}));
    w.ok(member, "PATCH", "/me", renamed).await;
    assert_eq!(ask("Zelda").await, StatusCode::OK);

    let who = w.app.member.id;
    let by = w.app.admin.id;
    store.set_nickname(who, "Zelda", by).await.unwrap();
    assert_eq!(ask("Zelda").await, StatusCode::BAD_REQUEST);
    store.clear_nickname(who, by).await.unwrap();
    assert_eq!(ask("Zelda").await, StatusCode::OK);

    assert_eq!(ask("Yorick").await, StatusCode::OK);
    let new = store.create_account("yorick", "Yorick", "x").await.unwrap();
    assert_eq!(ask("Yorick").await, StatusCode::BAD_REQUEST);
    store
        .close_account_for_deletion(new.id, None)
        .await
        .unwrap();
    assert_eq!(ask("Yorick").await, StatusCode::OK);
}

/// A webhook's account is nobody's name until a copy says a person stands behind it.
#[tokio::test]
async fn a_name_a_copy_brings_or_takes_is_noticed_at_once() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-agent-copied").await;
    let insert = "INSERT INTO users (id, username, display_name, created_at, is_webhook)
                  VALUES (?, ?, ?, 1, 1)";
    let (hook, other) = (UserId::generate(), UserId::generate());
    for (id, name) in [(hook, "Zelda"), (other, "Yorick")] {
        sqlx::query(insert)
            .bind(id)
            .bind(name.to_lowercase())
            .bind(name)
            .execute(&pool)
            .await
            .unwrap();
    }
    let taken = |name: &'static str| {
        let store = &store;
        async move {
            let names = store.taken_names().await.unwrap();
            names.is_somebody_elses(name, UserId::generate())
        }
    };
    assert!(!taken("Zelda").await);

    sqlx::query(
        "INSERT INTO imported_people (user_id, snowflake, display_name) VALUES (?, 7, 'z')",
    )
    .bind(hook)
    .execute(&pool)
    .await
    .unwrap();
    assert!(taken("Zelda").await, "named");

    sqlx::query("UPDATE imported_people SET user_id = ?")
        .bind(other)
        .execute(&pool)
        .await
        .unwrap();
    assert!(!taken("Zelda").await, "moved from");
    assert!(taken("Yorick").await, "moved to");

    sqlx::query("DELETE FROM imported_people")
        .execute(&pool)
        .await
        .unwrap();
    assert!(!taken("Yorick").await, "gone");
}
