// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What costs more than one call: several files, whole lists, many people put out at once. And
//! what a bad token costs those who share its address.

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;
use slimm_server::ratelimit::Class;
use uuid::Uuid;

use super::limits::{leave, limited_with};
use super::member_edit::MODERATOR;
use super::support::app::register_id;
use super::world::{PLAIN, World, make_bot, now_ms, number};

const FIVE: [(&str, &str, &str); 5] = [
    ("files[0]", "a.txt", "one"),
    ("files[1]", "b.txt", "two"),
    ("files[2]", "c.txt", "three"),
    ("files[3]", "d.txt", "four"),
    ("files[4]", "e.txt", "five"),
];

/// Sends five files while the budget has `left`, and says how long to wait.
async fn five_refused(name: &str, payload: Value, left: f64) -> (World, f64) {
    let (world, limiter, key) = limited_with(name, PLAIN).await;
    leave(&limiter, Class::Upload, &key, left);
    let path = format!("/channels/{}/messages", world.general);
    let reply = world.form(("POST", &path), payload, &FIVE).await;
    assert_eq!(reply.status, 429, "{}", reply.body);
    let wait = reply.body["retry_after"].as_f64().unwrap();
    (world, wait)
}

#[tokio::test]
async fn files_are_paid_for_together_before_the_first() {
    let named: Vec<Value> = (0..5).map(|id| json!({"id": id})).collect();
    let (world, wait) = five_refused("files-named", json!({"attachments": named}), 4.0).await;
    // One more is there after twenty seconds.
    assert!((10.0..=20.0).contains(&wait), "{wait}");
    let stored = "SELECT COUNT(*) FROM attachments";
    let stored: i64 = sqlx::query_scalar(stored)
        .fetch_one(&world.app.pool)
        .await
        .unwrap();
    assert_eq!(stored, 0);
    let path = format!("/channels/{}/messages", world.general);
    let four = json!({"attachments": named[..4]});
    let reply = world.form(("POST", &path), four, &FIVE[..4]).await;
    assert_eq!(
        reply.status, 200,
        "the refusal cost something: {}",
        reply.body
    );
}

/// The third is refused; the next try brings at least three, so there has to be room for more.
#[tokio::test]
async fn files_nobody_announced_wait_until_all_fit() {
    let (_, wait) = five_refused("files-unnamed", json!({"content": "x"}), 2.0).await;
    assert!((100.0..=120.0).contains(&wait), "{wait}");
}

#[tokio::test]
async fn a_whole_list_costs_a_call_for_each_page() {
    let rights = MODERATOR | Permissions::MANAGE_SERVER.bits();
    let (world, limiter, key) = limited_with("lists", rights).await;
    let said = world.say(json!({"content": "react"})).await;
    let message = format!(
        "/channels/{}/messages/{}",
        world.general,
        said["id"].as_str().unwrap()
    );
    let people = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 250)
        INSERT INTO users (id, username, display_name, password_hash, created_at)
        SELECT randomblob(16), 'p' || i, 'P', 'hash', 1 FROM n";
    let reactions = "INSERT INTO reactions (message_id, user_id, emoji, created_at)
        SELECT m.id, u.id, '\u{2705}', 1 FROM messages m, users u
        WHERE m.content = 'react' AND u.password_hash = 'hash'";
    for sql in [people, reactions] {
        sqlx::query(sql).execute(&world.app.pool).await.unwrap();
    }
    leave(&limiter, Class::AuthedRead, &key, 2.0);
    let who = format!("{message}/reactions/%E2%9C%85");
    let reply = world.call("GET", &who, Value::Null).await;
    assert_eq!(reply.status, 429, "three pages for the price of one");
    // The refusal took nothing, so this leaves one.
    world.get("/users/@me").await;
    let idle = format!("/guilds/{}/prune", world.guild);
    let reply = world.call("GET", &idle, Value::Null).await;
    assert_eq!(reply.status, 429, "two pages for the price of one");
}
