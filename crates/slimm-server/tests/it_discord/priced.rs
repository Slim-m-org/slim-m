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

#[tokio::test]
async fn a_bot_that_is_known_goes_on_behind_an_address_that_guesses() {
    let (world, limiter, _) = limited_with("guessed", PLAIN).await;
    let (stranger, _) = make_bot(&world.app, "stranger", PLAIN).await;
    leave(&limiter, Class::BotRefusal, "ip:unknown", 0.0);
    world.get("/users/@me").await;
    let reply = world.call_as(&stranger, "GET", "/users/@me", Value::Null);
    assert_eq!(reply.await.status, 429, "it was looked up");
}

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
    // The refusal took nothing, so there is still enough for this.
    world.get("/users/@me").await;
    leave(&limiter, Class::AuthedRead, &key, 1.0);
    let idle = format!("/guilds/{}/prune", world.guild);
    let reply = world.call("GET", &idle, Value::Null).await;
    assert_eq!(reply.status, 429, "two pages for the price of one");
}

/// One of them is out of reach, so the others go one by one, and still as one request.
#[tokio::test]
async fn a_bulk_ban_has_one_ceiling_for_what_it_deletes() {
    let world = World::with("bulk-ceiling", MODERATOR).await;
    let other = register_id(&world.app.store, "other").await;
    let general = Uuid::parse_str(&world.general_uuid).unwrap();
    for (from, who) in [(10_000, world.app.member.id), (20_000, other)] {
        let many = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 900)
            INSERT INTO messages (id, channel_id, author_id, seq, content, is_encrypted, created_at)
            SELECT randomblob(16), ?, ?, ? + i, 'spam', 0, ? FROM n";
        let query = sqlx::query(many).bind(general).bind(who).bind(from);
        let query = query.bind(now_ms() - 1000);
        query.execute(&world.app.pool).await.unwrap();
    }
    let owner = number(&world.app.admin.id.to_string());
    let who = [world.member_number(), number(&other.to_string()), owner];
    let path = format!("/guilds/{}/bulk-ban", world.guild);
    let body = json!({"user_ids": who, "delete_message_seconds": 3600});
    let done = world.ok("POST", &path, body).await;
    assert_eq!(done["banned_users"].as_array().unwrap().len(), 2);
    let left = async || -> i64 {
        let left = "SELECT COUNT(*) FROM messages WHERE content = 'spam' AND deleted_at IS NULL";
        sqlx::query_scalar(left)
            .fetch_one(&world.app.pool)
            .await
            .unwrap()
    };
    assert!(left().await > 0, "all of it was deleted before the answer");
    let gone = async {
        while left().await > 0 {
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
    };
    let within = std::time::Duration::from_secs(60);
    tokio::time::timeout(within, gone)
        .await
        .expect("the rest stayed");
}

/// One of them is out of reach, so they go one by one. A library waits and asks again; it would
/// not for people who are said to have failed.
#[tokio::test]
async fn a_bulk_ban_that_finds_no_place_is_a_wait() {
    let world = World::with("bulk-full", MODERATOR).await;
    let held = slimm_server::http::hold_removal_places().expect("nobody waits yet");
    let owner = number(&world.app.admin.id.to_string());
    let path = format!("/guilds/{}/bulk-ban", world.guild);
    let body = json!({"user_ids": [world.member_number(), owner], "delete_message_seconds": 3600});
    let full = world.call("POST", &path, body.clone()).await;
    assert_eq!(full.status, 429, "{}", full.body);
    assert_eq!(full.body["retry_after"], 30.0);
    drop(held);
    let done = world.ok("POST", &path, body).await;
    assert_eq!(done["banned_users"].as_array().unwrap().len(), 1);
}
