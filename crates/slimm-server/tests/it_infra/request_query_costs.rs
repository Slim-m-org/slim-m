// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a handful of hot reads and writes cost in statements, asserted as a
//! shape (flat as the input grows) rather than as a number that rots.
//!
//! Counts sqlx's `sqlx::query` tracing events through a global subscriber; a
//! thread-local one reads zero, see `permissions_batch_cost.rs`. One global
//! recorder means one test, so this file is a single sequence of scenarios.

use std::sync::{Arc, Mutex};

use axum::body::Body;
use axum::http::Request;
use serde_json::{Value, json};
use slimm_server::bot_ui::{UiEntry, UiRegistration};
use slimm_server::hub::CreatedLookups;
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::{BotCommand, JoinPolicy, NewMessage, Store};
use tower::ServiceExt;
use tracing::Subscriber;
use tracing::field::{Field, Visit};
use tracing_subscriber::Registry;
use tracing_subscriber::layer::{Context, Layer, SubscriberExt};

use crate::support;
use support::room_world::{canned_room_wasm, room_world};

type Log = Arc<Mutex<Vec<String>>>;

struct RecordStatements(Log);

struct Statement(String);

impl Visit for Statement {
    fn record_str(&mut self, field: &Field, value: &str) {
        if field.name() == "db.statement" {
            self.0 = value.to_owned();
        }
    }

    fn record_debug(&mut self, field: &Field, value: &dyn std::fmt::Debug) {
        if field.name() == "db.statement" && self.0.is_empty() {
            self.0 = format!("{value:?}");
        }
    }
}

impl<S: Subscriber> Layer<S> for RecordStatements {
    fn on_event(&self, event: &tracing::Event<'_>, _ctx: Context<'_, S>) {
        if event.metadata().target() != "sqlx::query" {
            return;
        }
        let mut statement = Statement(String::new());
        event.record(&mut statement);
        let sql = statement.0.trim();
        // sqlx's own setup for a connection the pool opens mid-window, not a statement the work ran.
        if sql.starts_with("PRAGMA ") {
            return;
        }
        self.0.lock().unwrap().push(sql.to_owned());
    }
}

/// A game sends many small inputs, so what a new member may write is only looked up when one
/// holds something that could be refused.
async fn a_room_input_reads_nothing_about_its_sender(log: &Log) {
    let counter = canned_room_wasm(&json!({ "$slim": "room/1", "state": { "n": 1 } }));
    let r = room_world("slimm-input-costs", "counter", counter).await;
    r.w.store.set_join_policy(JoinPolicy::Open).await.unwrap();
    let ava = r.player("ava").await;
    r.join_call(&ava);
    let looks = |ran: &[String]| {
        let limit = |sql: &&String| sql.contains("new_account");
        ran.iter().filter(limit).count()
    };
    let moves = r#"{"x":12.5,"y":-3,"keys":["w","a"]}"#;
    for input in ["4", moves, r#"{"say":"hello @ben"}"#] {
        let (ran, (status, body)) = statements_of(log, r.input(&ava, input)).await;
        assert_eq!(status, 200, "{input}: {body}");
        assert_eq!(looks(&ran), 0, "{input}: {ran:?}");
    }
    let link = r.input(&ava, "https://a.io");
    let (ran, (status, _)) = statements_of(log, link).await;
    assert_eq!(status, 400);
    assert!(looks(&ran) > 0, "the look itself has to be seen: {ran:?}");
}

/// The statements `work` ran, in order.
async fn statements_of<T>(
    log: &Log,
    work: impl std::future::Future<Output = T>,
) -> (Vec<String>, T) {
    let before = log.lock().unwrap().len();
    let out = work.await;
    let ran = log.lock().unwrap()[before..].to_vec();
    (ran, out)
}

async fn sync_statements(log: &Log, app: &axum::Router, token: &str, scopes: Vec<Value>) -> usize {
    let (ran, status) = statements_of(log, async {
        app.clone()
            .oneshot(
                Request::post("/sync")
                    .header("authorization", format!("Bearer {token}"))
                    .header("content-type", "application/json")
                    .body(Body::from(json!({ "scopes": scopes }).to_string()))
                    .unwrap(),
            )
            .await
            .unwrap()
            .status()
    })
    .await;
    assert_eq!(status, 200);
    ran.len()
}

async fn add_bot(store: &Store, admin: UserId, name: &str) -> UserId {
    let bot = store
        .create_bot(name, name, Permissions::NONE, admin)
        .await
        .unwrap()
        .bot
        .user_id;
    let command = BotCommand {
        name: "ping".to_owned(),
        description: "pong".to_owned(),
        usage: None,
        permission: None,
        options: Vec::new(),
        dm: true,
    };
    store
        .set_bot_commands(bot, &format!("{name}!"), &[command], None)
        .await
        .unwrap();
    let entry = UiEntry {
        id: "act".to_owned(),
        label: "Act".to_owned(),
        icon: None,
        permission: None,
        options: Vec::new(),
    };
    let ui = UiRegistration {
        message_menu: vec![entry],
        call_controls: Vec::new(),
    };
    store.set_bot_ui(bot, &ui).await.unwrap();
    bot
}

async fn channel_with_messages(store: &Store, name: &str, author: UserId) -> ChannelId {
    let channel = store.create_channel(name, "text").await.unwrap().id;
    store
        .send_message(NewMessage::plain(
            channel,
            author,
            MessageId::generate(),
            "hello",
        ))
        .await
        .unwrap();
    channel
}

#[tokio::test]
async fn hot_reads_and_writes_cost_a_flat_number_of_statements() {
    let log: Log = Arc::default();
    tracing::subscriber::set_global_default(
        Registry::default().with(RecordStatements(log.clone())),
    )
    .expect("a global subscriber needs nextest's one process per test");
    let (store, _guard) = support::new_store("slimm-request-costs").await;
    let admin = support::app::register_account(&store, "admin").await;
    let general = support::app::general_channel_id(&store).await;
    let general = ChannelId(general.parse().unwrap());
    assert!(
        !log.lock().unwrap().is_empty(),
        "the recorder must see sqlx"
    );

    // A derived key is read from the database once, not on every module run.
    let (first, key) = statements_of(&log, store.module_caller_key()).await;
    let (again, same) = statements_of(&log, store.module_caller_key()).await;
    assert!(!first.is_empty());
    assert_eq!(key.unwrap(), same.unwrap());
    assert!(again.is_empty(), "a repeat read ran {again:?}");

    // Bot discovery asks for every bot's view access in one batch, however many bots there are.
    add_bot(&store, admin.id, "alpha").await;
    let (one_commands, _) =
        statements_of(&log, store.visible_bot_commands(general, Permissions::ALL)).await;
    let (one_ui, _) = statements_of(&log, store.visible_bot_ui(general, Permissions::ALL)).await;
    for name in ["bravo", "charlie", "delta", "echo", "foxtrot"] {
        add_bot(&store, admin.id, name).await;
    }
    let (six_commands, commands) =
        statements_of(&log, store.visible_bot_commands(general, Permissions::ALL)).await;
    let (six_ui, ui) = statements_of(&log, store.visible_bot_ui(general, Permissions::ALL)).await;
    assert_eq!(commands.unwrap().len(), 6);
    assert_eq!(ui.unwrap().len(), 6);
    assert_eq!(
        six_commands.len(),
        one_commands.len(),
        "bot-commands statements grew with the bot count: {six_commands:?}"
    );
    assert_eq!(
        six_ui.len(),
        one_ui.len(),
        "bot-ui statements grew with the bot count: {six_ui:?}"
    );

    // A message mentioning nobody takes no write turn, and clearing a stored mention still does.
    let message = store
        .send_message(NewMessage::plain(
            general,
            admin.id,
            MessageId::generate(),
            "hello",
        ))
        .await
        .unwrap()
        .message
        .id;
    let (ran, result) =
        statements_of(&log, store.set_message_mentions(message, &[], None, &[])).await;
    result.unwrap();
    assert!(
        ran.iter().all(|sql| !sql.starts_with("DELETE")),
        "an empty mention set for a fresh message ran {ran:?}"
    );
    store
        .set_message_mentions(message, &[admin.id], None, &[])
        .await
        .unwrap();
    store
        .set_message_mentions(message, &[], None, &[])
        .await
        .unwrap();
    let still = store
        .mentioned_messages_for(admin.id, &[message])
        .await
        .unwrap();
    assert!(
        still.is_empty(),
        "an edit that drops every mention clears them"
    );

    // A reconnect with every cursor current costs the same for 3 channels as for 12.
    let mut channels = vec![general];
    for n in 0..11 {
        channels.push(channel_with_messages(&store, &format!("room-{n}"), admin.id).await);
    }
    let mut current = Vec::new();
    for channel in &channels {
        current.push(json!({
            "channel_id": channel.to_string(),
            "after_seq": store.latest_message_seq(*channel).await.unwrap(),
            "after_op_seq": store.latest_message_op_seq(*channel).await.unwrap(),
        }));
    }
    let app = support::app::app(store.clone());
    sync_statements(&log, &app, &admin.token, current[..1].to_vec()).await;
    let few = sync_statements(&log, &app, &admin.token, current[..3].to_vec()).await;
    let many = sync_statements(&log, &app, &admin.token, current).await;
    assert_eq!(many, few, "sync grew from {few} to {many} statements");

    plain_words_ask_nothing_of_what_bots_brought(&log, &app, &store, (&admin, general)).await;

    // A search parses its FTS5 query at most once, and plain words need no parse at all.
    for (q, probes) in [("hello", 0), ("hel*", 1)] {
        let (ran, status) = statements_of(&log, async {
            app.clone()
                .oneshot(
                    Request::get(format!("/channels/{general}/messages/search?q={q}"))
                        .header("authorization", format!("Bearer {}", admin.token))
                        .body(Body::empty())
                        .unwrap(),
                )
                .await
                .unwrap()
                .status()
        })
        .await;
        assert_eq!(status, 200);
        let parsed = ran
            .iter()
            .filter(|sql| sql.contains("FROM messages_fts WHERE messages_fts MATCH ? LIMIT 1"))
            .count();
        assert_eq!(parsed, probes, "search for {q:?} ran {ran:?}");
    }

    a_room_input_reads_nothing_about_its_sender(&log).await;
}

/// Words from an app have no layout, webhook picture or command, and no read asks for one, neither
/// for the answer nor for those who watch.
async fn plain_words_ask_nothing_of_what_bots_brought(
    log: &Log,
    app: &axum::Router,
    store: &Store,
    (admin, general): (&support::app::Account, ChannelId),
) {
    let id = MessageId::generate();
    let body = json!({ "id": id.to_string(), "content": "just words" });
    let (ran, status) = statements_of(log, async {
        let post = Request::post(format!("/channels/{general}/messages"))
            .header("authorization", format!("Bearer {}", admin.token))
            .header("content-type", "application/json")
            .body(Body::from(body.to_string()))
            .unwrap();
        let status = app.clone().oneshot(post).await.unwrap().status();
        CreatedLookups::of_plain(false)
            .get(store, id)
            .await
            .unwrap();
        status
    })
    .await;
    assert_eq!(status, 200);
    let reads = |table: &str| {
        let from = format!("FROM {table}");
        ran.iter().filter(|sql| sql.contains(&from)).count()
    };
    let channel_reads = ran
        .iter()
        .filter(|sql| sql.contains("FROM channels WHERE id = ? AND"));
    assert!(channel_reads.count() <= 3, "{ran:?}");
    for table in [
        "message_layouts",
        "webhook_message_pictures",
        "message_command_causes",
    ] {
        assert_eq!(reads(table), 0, "{table} in {ran:?}");
    }
    assert_eq!(reads("discord_id_overrides"), 1, "{ran:?}");

    let (ran, page) = statements_of(log, async {
        let path = format!("/channels/{general}/messages");
        support::app::call_as(app, "GET", &path, &admin.token, None).await
    })
    .await;
    assert_eq!(page.0, 200);
    let looks = ran.iter().filter(|sql| sql.contains("message_layouts"));
    assert_eq!(looks.count(), 1, "one look for all three: {ran:?}");
}
