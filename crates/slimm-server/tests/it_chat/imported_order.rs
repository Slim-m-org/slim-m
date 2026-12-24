// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A channel whose history was copied in counts down from 2^40 and up from there.
//! Every reader of `seq` has to hold for that: numbers far above one, a first
//! message that is not number one, and gaps between neighbours.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::store::Store;
use sqlx::SqlitePool;

use crate::support;
use support::app::{Account, call, register_account, router};

const BASE: i64 = 1 << 40;
const STEP: i64 = 1024;
const HISTORY: i64 = 230;
const YEAR_MS: i64 = 365 * 86_400_000;

struct World {
    store: Store,
    pool: SqlitePool,
    router: axum::Router,
    admin: Account,
    member: Account,
    channel: ChannelId,
    /// Newest first, as they are copied.
    history: Vec<MessageId>,
    _db: support::TestDbGuard,
}

/// The number the `n`th newest copied message takes.
fn place(n: i64) -> i64 {
    BASE - 1 - n * STEP
}

fn now_ms() -> i64 {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH);
    now.unwrap().as_millis() as i64
}

async fn world(prefix: &str) -> World {
    let (store, pool, db) = support::new_store_with_pool(prefix).await;
    let admin = register_account(&store, "admin").await;
    let member = register_account(&store, "member").await;
    let channel = store.create_channel("moved", "text").await.unwrap().id;
    sqlx::query(
        "UPDATE channel_seq_counters SET next_seq = ? WHERE channel_id = ? AND stream = 'message'",
    )
    .bind(BASE)
    .bind(channel)
    .execute(&pool)
    .await
    .unwrap();
    let mut history = Vec::new();
    let start = now_ms() - YEAR_MS;
    for n in 0..HISTORY {
        let id = MessageId::generate();
        sqlx::query("INSERT INTO messages (id, channel_id, author_id, seq, content, created_at) VALUES (?, ?, ?, ?, ?, ?)")
            .bind(id)
            .bind(channel)
            .bind(admin.id)
            .bind(place(n))
            .bind(format!("walnut {n}"))
            .bind(start - n * 1000)
            .execute(&pool)
            .await
            .unwrap();
        history.push(id);
    }
    for user in [admin.id, member.id] {
        read_up_to(&pool, user, channel, BASE - 1).await;
    }
    World {
        router: router(store.clone()),
        store,
        pool,
        admin,
        member,
        channel,
        history,
        _db: db,
    }
}

async fn read_up_to(pool: &SqlitePool, user: UserId, channel: ChannelId, seq: i64) {
    sqlx::query("INSERT OR REPLACE INTO read_states (user_id, channel_id, last_read_seq, updated_at) VALUES (?, ?, ?, 1)")
        .bind(user)
        .bind(channel)
        .bind(seq)
        .execute(pool)
        .await
        .unwrap();
}

impl World {
    async fn ok(&self, method: &str, uri: &str, token: &str, body: Option<Value>) -> Value {
        let (status, body) = call(&self.router, method, uri, Some(token), body).await;
        assert!(status.is_success(), "{method} {uri}: {status} {body}");
        body
    }

    async fn page(&self, query: &str) -> Vec<Value> {
        let uri = format!("/channels/{}/messages?{query}", self.channel);
        let body = self.ok("GET", &uri, &self.member.token, None).await;
        body.as_array()
            .or_else(|| body["messages"].as_array())
            .unwrap_or_else(|| panic!("no page in {body}"))
            .clone()
    }

    async fn send(&self, content: &str) -> Value {
        let uri = format!("/channels/{}/messages", self.channel);
        let body = json!({ "id": MessageId::generate().to_string(), "content": content });
        self.ok("POST", &uri, &self.admin.token, Some(body)).await
    }

    async fn unread(&self) -> i64 {
        let states = self
            .ok("GET", "/read-states", &self.member.token, None)
            .await;
        let channel = self.channel.to_string();
        states
            .as_array()
            .unwrap()
            .iter()
            .find(|state| state["channel_id"] == channel)
            .map_or(0, |state| state["unread"].as_i64().unwrap())
    }

    async fn sync(&self, after_seq: i64) -> Value {
        let body = json!({ "scopes": [{
            "channel_id": self.channel.to_string(), "after_seq": after_seq, "after_op_seq": 0,
        }] });
        let mut answer = self
            .ok("POST", "/sync", &self.member.token, Some(body))
            .await;
        answer["scopes"][0].take()
    }
}

fn seqs(page: &[Value]) -> Vec<i64> {
    let mut seqs: Vec<i64> = page.iter().map(|m| m["seq"].as_i64().unwrap()).collect();
    seqs.sort_unstable();
    seqs
}

#[tokio::test]
async fn the_first_live_message_takes_the_number_after_the_history() {
    let w = world("slimm-imported-order-send").await;
    assert_eq!(w.send("hello").await["seq"], json!(BASE));
    assert_eq!(w.send("again").await["seq"], json!(BASE + 1));
}

#[tokio::test]
async fn paging_back_reaches_the_first_message_and_stops() {
    let w = world("slimm-imported-order-page").await;
    w.send("hello").await;
    let mut seen = Vec::new();
    let mut before = None;
    loop {
        let query = before.map_or("limit=50".to_owned(), |b: i64| {
            format!("limit=50&before={b}")
        });
        let page = seqs(&w.page(&query).await);
        let Some(first) = page.first() else { break };
        before = Some(*first);
        seen.splice(0..0, page);
    }
    let mut expected: Vec<i64> = (0..HISTORY).rev().map(place).collect();
    expected.push(BASE);
    assert_eq!(seen, expected);
}

#[tokio::test]
async fn copied_history_is_never_unread_and_new_messages_are() {
    let w = world("slimm-imported-order-unread").await;
    assert_eq!(w.unread().await, 0);
    w.send("one").await;
    w.send("two").await;
    assert_eq!(w.unread().await, 2);
    let uri = format!("/channels/{}/read", w.channel);
    let body = json!({ "seq": BASE + 1 });
    w.ok("PUT", &uri, &w.member.token, Some(body)).await;
    assert_eq!(w.unread().await, 0);
}

#[tokio::test]
async fn an_account_made_after_the_copy_starts_read_up() {
    let w = world("slimm-imported-order-newcomer").await;
    let invite = w
        .ok("POST", "/invites", &w.admin.token, Some(json!({})))
        .await;
    let body = json!({
        "username": "newcomer", "password": "hunter2hunter2", "device_name": "cli",
        "invite_code": invite["code"],
    });
    let (status, body) = call(&w.router, "POST", "/auth/register", None, Some(body)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let token = body["access_token"].as_str().unwrap();
    let states = w.ok("GET", "/read-states", token, None).await;
    let unread: i64 = states
        .as_array()
        .unwrap()
        .iter()
        .map(|s| s["unread"].as_i64().unwrap())
        .sum();
    assert_eq!(unread, 0);
}

#[tokio::test]
async fn a_client_that_never_saw_the_channel_is_told_to_start_over() {
    let w = world("slimm-imported-order-reset").await;
    let scope = w.sync(0).await;
    assert_eq!(scope["reset"], json!(true));
    assert_eq!(scope["latest_seq"], json!(BASE - 1));
}

#[tokio::test]
async fn a_client_that_is_caught_up_gets_only_the_new_messages() {
    let w = world("slimm-imported-order-sync").await;
    w.send("hello").await;
    let scope = w.sync(BASE - 1).await;
    assert_eq!(scope["reset"], json!(false));
    assert_eq!(seqs(scope["messages"].as_array().unwrap()), [BASE]);
}

#[tokio::test]
async fn search_walks_the_whole_history() {
    let w = world("slimm-imported-order-search").await;
    let mut found = 0;
    let mut before = String::new();
    loop {
        let uri = format!("/search/messages?q=walnut&limit=100{before}");
        let body = w.ok("GET", &uri, &w.member.token, None).await;
        let page = body
            .as_array()
            .or_else(|| body["messages"].as_array())
            .unwrap();
        found += page.len() as i64;
        let Some(last) = page.last() else { break };
        before = format!("&before_id={}", last["id"].as_str().unwrap());
    }
    assert_eq!(found, HISTORY);
}

#[tokio::test]
async fn a_link_to_an_old_message_opens() {
    let w = world("slimm-imported-order-link").await;
    let oldest = w.history.last().unwrap();
    let uri = format!("/channels/{}/messages/{oldest}", w.channel);
    let message = w.ok("GET", &uri, &w.member.token, None).await;
    let seq = message["seq"].as_i64().unwrap();
    assert_eq!(seq, place(HISTORY - 1));
    let around = seqs(&w.page(&format!("limit=5&before={}", seq + 1)).await);
    assert_eq!(around, [seq]);
}

#[tokio::test]
async fn retention_prunes_copied_history_by_its_age() {
    let w = world("slimm-imported-order-retention").await;
    w.send("fresh").await;
    w.store.set_message_retention_days(30).await.unwrap();
    while !w
        .store
        .sweep_message_retention()
        .await
        .unwrap()
        .pruned
        .is_empty()
    {}
    assert_eq!(seqs(&w.page("limit=50").await), [BASE]);
}

#[tokio::test]
async fn a_channel_that_keeps_its_messages_keeps_the_copied_ones() {
    let w = world("slimm-imported-order-keep").await;
    w.store.set_message_retention_days(30).await.unwrap();
    sqlx::query(
        "INSERT INTO channel_retention (channel_id, retention_days, updated_at) VALUES (?, 0, 1)",
    )
    .bind(w.channel)
    .execute(&w.pool)
    .await
    .unwrap();
    let swept = w.store.sweep_message_retention().await.unwrap();
    assert!(swept.pruned.is_empty());
}

#[tokio::test]
async fn a_member_export_holds_every_copied_message() {
    let w = world("slimm-imported-order-export").await;
    let (token, id) = support::exports::account(&w.store, "writer").await;
    let writer = UserId(id.parse().unwrap());
    sqlx::query("UPDATE messages SET author_id = ?")
        .bind(writer)
        .execute(&w.pool)
        .await
        .unwrap();
    let exports = support::exports::world(w.store.clone());
    let archive = exports.archive(&token, "member").await;
    assert_eq!(archive.lines("messages.jsonl").len() as i64, HISTORY);
}
