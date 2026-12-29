// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A custom emoji's reactions under its `:name:` and under its id.

use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use axum::Router;
use serde_json::{Value, json};
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::store::{NewMessage, Store};
use tower::ServiceExt;
use tracing_subscriber::layer::SubscriberExt;
use uuid::Uuid;

use crate::support;
use support::app::{call_as, general_channel_id, json_body, register_account, request};
use support::statements::CountQueries;
use support::ws::{connect, read_frame_of_type, serve};

struct World {
    store: Store,
    pool: sqlx::SqlitePool,
    app: Router,
    state: slimm_server::http::AppState,
    channel: ChannelId,
    admin: (UserId, String),
    _guard: support::TestDbGuard,
}

async fn world(prefix: &str) -> World {
    let (store, pool, guard) = support::new_store_with_pool(prefix).await;
    let admin = register_account(&store, "admin").await;
    let ctx = store.authenticate(&admin.token).await.unwrap().unwrap();
    let channel = ChannelId(general_channel_id(&store).await.parse().unwrap());
    let state = support::app::state(store.clone());
    World {
        app: slimm_server::http::router(state.clone()),
        state,
        admin: (ctx.user_id, admin.token),
        store,
        pool,
        channel,
        _guard: guard,
    }
}

impl World {
    async fn emoji(&self, name: &str) -> String {
        let mut asked = request(
            "POST",
            &format!("/emoji?name={name}"),
            Some(&self.admin.1),
            None,
        );
        *asked.body_mut() = support::images::small_png().into();
        let made = json_body(self.app.clone().oneshot(asked).await.unwrap()).await;
        made["id"].as_str().unwrap().to_owned()
    }

    async fn member(&self, name: &str) -> (UserId, String) {
        let made = register_account(&self.store, name).await;
        let ctx = self.store.authenticate(&made.token).await.unwrap().unwrap();
        (ctx.user_id, made.token)
    }

    async fn message(&self) -> MessageId {
        let id = MessageId::generate();
        let new = NewMessage::plain(self.channel, self.admin.0, id, "hi");
        self.store.send_message(new).await.unwrap();
        id
    }

    /// A row as it was written before, whatever the server would do now.
    async fn raw(&self, message: MessageId, user: UserId, key: &str, at: i64) {
        sqlx::query(
            "INSERT INTO reactions (message_id, user_id, emoji, created_at) VALUES (?, ?, ?, ?)",
        )
        .bind(message)
        .bind(user)
        .bind(key)
        .bind(at)
        .execute(&self.pool)
        .await
        .unwrap();
    }

    async fn copied(&self, message: MessageId, key: &str, count: i64, position: i64) {
        sqlx::query(
            "INSERT INTO imported_reactions (message_id, emoji, count, position) VALUES (?, ?, ?, ?)",
        )
        .bind(message)
        .bind(key)
        .bind(count)
        .bind(position)
        .execute(&self.pool)
        .await
        .unwrap();
    }

    async fn ask(&self, method: &str, uri: &str, token: &str) -> (u16, Value) {
        let (status, said) = call_as(&self.app, method, uri, token, None::<Value>).await;
        (status.as_u16(), said)
    }

    async fn page(&self, token: &str) -> Value {
        let uri = format!("/channels/{}/messages", self.channel);
        self.ask("GET", &uri, token).await.1
    }

    async fn on(&self, message: MessageId, token: &str) -> Value {
        let page = self.page(token).await;
        let all = page.as_array().unwrap();
        let one = all.iter().find(|m| m["id"] == message.to_string()).unwrap();
        one["reactions"].clone()
    }
}

fn at(message: MessageId, key: &str) -> String {
    let key: String = url::form_urlencoded::byte_serialize(key.as_bytes()).collect();
    format!("/messages/{message}/reactions/{key}")
}

/// Every mix of who holds which spelling, beside a copied count: read, live frame and list agree.
#[tokio::test(flavor = "multi_thread")]
async fn a_live_frame_says_what_a_fresh_read_says() {
    let w = world("slimm-rev-live").await;
    let party = w.emoji("party").await;
    let wave = w.emoji("wave_x").await;
    let message = w.message().await;
    let (ann, ann_token) = w.member("ann").await;
    let (ben, ben_token) = w.member("ben").await;
    let (cat, _) = w.member("cat").await;
    w.raw(message, ann, &party, 10).await;
    w.raw(message, ben, ":party:", 20).await;
    w.raw(message, ben, &party, 5).await;
    w.raw(message, cat, &wave, 30).await;
    w.copied(message, &party, 9, 1).await;
    w.copied(message, "\u{1F44D}", 2, 0).await;

    let session = w.store.open_session(ben, "phone").await.unwrap();
    let ctx = w
        .store
        .authenticate(&session.access_token)
        .await
        .unwrap()
        .unwrap();
    let ticket = w.store.mint_ws_ticket(&ctx).await.unwrap().0;
    let addr = serve(w.state.clone()).await;
    let mut ws = connect(addr, &ticket).await;

    let steps = [
        ("PUT", at(message, ":wave_x:"), ann_token.as_str()),
        ("PUT", at(message, &wave), ben_token.as_str()),
        ("DELETE", at(message, ":party:"), ann_token.as_str()),
        ("DELETE", at(message, &party), ben_token.as_str()),
        ("PUT", at(message, &party), ben_token.as_str()),
        (
            "DELETE",
            at(message, &wave.to_uppercase()),
            ben_token.as_str(),
        ),
    ];
    for (method, uri, token) in steps {
        let (status, said) = w.ask(method, &uri, token).await;
        assert_eq!(status, 204, "{method} {uri}: {said}");
        let live = read_frame_of_type(&mut ws, "reactions.changed").await;
        let fresh = w.on(message, &ben_token).await;
        assert_eq!(live["reactions"], fresh, "after {method} {uri}");
    }
    let last = w.on(message, &ben_token).await;
    assert_eq!(
        last,
        json!([
            {"emoji": "\u{1F44D}", "count": 2, "reacted": false},
            {"emoji": ":party:", "count": 10, "reacted": true},
            {"emoji": ":wave_x:", "count": 2, "reacted": false},
        ])
    );
}

/// Pages of one, over people under one, the other and both spellings, hold everybody once.
#[tokio::test(flavor = "multi_thread")]
async fn pages_of_who_reacted_hold_everybody_once() {
    let w = world("slimm-rev-pages").await;
    let party = w.emoji("party").await;
    let message = w.message().await;
    let mut all = Vec::new();
    for n in 0..9_i64 {
        let (id, _) = w.member(&format!("member{n}")).await;
        // The same moment for several, and both spellings at different times for a third.
        match n % 3 {
            0 => w.raw(message, id, &party, 100).await,
            1 => w.raw(message, id, ":party:", 100 + n).await,
            _ => {
                w.raw(message, id, ":party:", 100).await;
                w.raw(message, id, &party, 100 + n).await;
            }
        }
        all.push(id.to_string());
    }
    for key in [":party:", party.as_str()] {
        let mut seen = Vec::new();
        let mut after = String::new();
        loop {
            let uri = format!("{}?limit=1{after}", at(message, key));
            let (_, page) = w.ask("GET", &uri, &w.admin.1).await;
            seen.push(page["users"][0]["user_id"].as_str().unwrap().to_owned());
            match page["next_cursor"].as_str() {
                Some(next) => after = format!("&after={next}"),
                None => break,
            }
        }
        seen.sort();
        let mut wanted = all.clone();
        wanted.sort();
        assert_eq!(seen, wanted, "{key}");
    }
}

/// An emoji that is gone: its copied chip goes, one by name stays, and a new one of the name does
/// not take the old copied count.
#[tokio::test(flavor = "multi_thread")]
async fn a_removed_emoji_takes_its_copied_count_along() {
    let w = world("slimm-rev-gone").await;
    let party = w.emoji("party").await;
    let message = w.message().await;
    let (ann, ann_token) = w.member("ann").await;
    w.raw(message, ann, &party, 10).await;
    w.copied(message, &party, 9, 0).await;
    assert_eq!(w.on(message, &ann_token).await[0]["count"], 10);
    w.ask("DELETE", &format!("/emoji/{party}"), &w.admin.1)
        .await;
    assert_eq!(w.on(message, &ann_token).await, json!([]));
    assert_eq!(w.ask("PUT", &at(message, &party), &ann_token).await.0, 400);
    assert_eq!(
        w.ask("DELETE", &at(message, &party), &ann_token).await.0,
        204
    );
    w.emoji("party").await;
    assert_eq!(w.on(message, &ann_token).await, json!([]));
}

async fn many(w: &World, message: MessageId, people: usize, key: &str) {
    let mut tx = w.pool.begin().await.unwrap();
    for n in 0..people {
        let id = Uuid::now_v7();
        sqlx::query(
            "INSERT INTO users (id, username, display_name, created_at) VALUES (?, ?, ?, 1)",
        )
        .bind(id)
        .bind(format!("crowd{n}x{}", id.simple()))
        .bind("crowd")
        .execute(&mut *tx)
        .await
        .unwrap();
        sqlx::query(
            "INSERT INTO reactions (message_id, user_id, emoji, created_at) VALUES (?, ?, ?, ?)",
        )
        .bind(message)
        .bind(id)
        .bind(key)
        .bind(n as i64)
        .execute(&mut *tx)
        .await
        .unwrap();
    }
    tx.commit().await.unwrap();
}

/// Taking everybody's reactions off a busy message asks the database as often for many as for few.
#[tokio::test(flavor = "multi_thread")]
async fn clearing_a_busy_message_costs_no_statement_per_person() {
    let count = Arc::new(AtomicUsize::new(0));
    let subscriber = tracing_subscriber::registry().with(CountQueries(count.clone()));
    tracing::subscriber::set_global_default(subscriber).unwrap();
    let w = world("slimm-rev-clear").await;
    w.emoji("party").await;
    let mut costs = Vec::new();
    for people in [2, 200, 5000] {
        let message = w.message().await;
        many(&w, message, people, ":party:").await;
        let before = count.load(Ordering::Relaxed);
        let uri = format!("/messages/{message}/reactions");
        assert_eq!(w.ask("DELETE", &uri, &w.admin.1).await.0, 204);
        costs.push((people, count.load(Ordering::Relaxed) - before));
    }
    assert!(costs[1].1 <= costs[0].1 + 5, "{costs:?}");
}
