// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whom a message lets into a private thread, and what a bot hears when it is taken out.

use serde_json::{Value, json};
use slimm_server::ids::ChannelId;
use slimm_server::ratelimit::Class;

use super::channel_edit::{KEEPER, at};
use super::limits::{leave, limited_with};
use super::socket::{EVERYTHING, Live};
use super::support::app::register_account;
use super::world::{World, make_bot, number};

impl World {
    async fn people_in(&self, thread: &Value) -> usize {
        let people = self.get(&format!("{}/thread-members", at(thread))).await;
        people.as_array().unwrap().len()
    }
}

#[tokio::test]
async fn a_mention_brings_somebody_into_a_private_thread() {
    let world = World::with("private-mention", KEEPER).await;
    let thread = world.private_thread("Ticket").await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let path = format!("{}/messages", at(&thread));
    let text = format!("<@{}> hello", world.member_number());
    // Named but not to be pinged, so not let in either.
    let quiet = json!({"content": text, "allowed_mentions": {"parse": []}});
    world.ok("POST", &path, quiet).await;
    assert_eq!(world.member_gets_to("Ticket").await, (false, false));
    world.ok("POST", &path, json!({"content": text})).await;
    let told = live.next("THREAD_MEMBERS_UPDATE").await;
    assert_eq!(told["added_members"][0]["user_id"], world.member_number());
    assert_eq!(world.member_gets_to("Ticket").await, (true, true));
}

#[tokio::test]
async fn a_layout_brings_in_whom_it_may_ping() {
    let world = World::with("private-layout", KEEPER).await;
    let thread = world.private_thread("Ticket").await;
    let path = format!("{}/messages", at(&thread));
    let text = format!("<@{}> hello", world.member_number());
    let mut laid = json!({"flags": 1 << 15, "components": [{"type": 10, "content": text}]});
    laid["allowed_mentions"] = json!({"parse": []});
    world.ok("POST", &path, laid.clone()).await;
    assert_eq!(world.member_gets_to("Ticket").await, (false, false));
    laid["allowed_mentions"] = json!({"parse": ["users"]});
    world.ok("POST", &path, laid).await;
    assert_eq!(world.member_gets_to("Ticket").await, (true, true));
}

#[tokio::test]
async fn a_refused_message_brings_nobody_in() {
    let (world, limiter, key) = limited_with("private-refused", KEEPER).await;
    let thread = world.private_thread("Ticket").await;
    let path = format!("{}/messages", at(&thread));
    let text = format!("<@{}> hello", world.member_number());
    leave(&limiter, Class::Write, &key, 0.0);
    let sent = world.call("POST", &path, json!({"content": text})).await;
    assert_eq!(sent.status, 429);
    assert_eq!(world.member_gets_to("Ticket").await, (false, false));
    let long =
        json!({"content": text, "sticker_ids": ["1"], "embeds": [{"title": "x".repeat(300)}]});
    assert_eq!(world.call("POST", &path, long).await.status, 400);
    assert_eq!(world.member_gets_to("Ticket").await, (false, false));
}

#[tokio::test]
async fn one_message_brings_in_only_so_many() {
    let world = World::with("private-crowd", KEEPER).await;
    let thread = world.private_thread("Ticket").await;
    let mut text = String::new();
    for n in 0..30 {
        let one = register_account(&world.app.store, &format!("crowd{n}")).await;
        text.push_str(&format!("<@{}>", number(&one.id.to_string())));
    }
    let path = format!("{}/messages", at(&thread));
    world.ok("POST", &path, json!({"content": text})).await;
    assert_eq!(world.people_in(&thread).await, 26);
}

#[tokio::test]
async fn a_full_thread_takes_nobody_more() {
    let world = World::with("private-full", KEEPER).await;
    let thread = world.private_thread("Ticket").await;
    let rows = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 999)
                INSERT INTO users (id, username, display_name, password_hash, created_at)
                SELECT randomblob(16), 'many' || i, 'many', 'x', 1 FROM n";
    sqlx::query(rows).execute(&world.app.pool).await.unwrap();
    let rows = "INSERT INTO thread_members (channel_id, user_id, joined_at)
                SELECT p.channel_id, u.id, 1 FROM private_threads p, users u
                WHERE u.username LIKE 'many%'";
    sqlx::query(rows).execute(&world.app.pool).await.unwrap();
    let member = format!("{}/thread-members/{}", at(&thread), world.member_number());
    world
        .refused(("PUT", &member), Value::Null, 400, 30033)
        .await;
    assert_eq!(world.member_gets_to("Ticket").await, (false, false));
}

#[tokio::test]
async fn a_bot_hears_that_it_was_taken_out_and_nothing_of_others() {
    let world = World::with("private-taken-out", KEEPER).await;
    let (other, other_uuid) = make_bot(&world.app, "other", 0).await;
    let thread = world.private_thread("Ticket").await;
    let mut live = Live::open(super::socket::listen(&world).await, "").await;
    live.identify(&other, EVERYTHING).await;
    live.next("GUILD_CREATE").await;
    let people = format!("{}/thread-members", at(&thread));
    let person = format!("{people}/{}", world.member_number());
    let bot = format!("{people}/{}", number(&other_uuid));
    for method in ["PUT", "DELETE"] {
        world.ok(method, &person, Value::Null).await;
    }
    assert_eq!(live.until_quiet().await, Vec::<String>::new());
    world.ok("PUT", &bot, Value::Null).await;
    let told = live.next("THREAD_MEMBERS_UPDATE").await;
    assert_eq!(told["added_members"][0]["user_id"], number(&other_uuid));
    world.ok("DELETE", &bot, Value::Null).await;
    let told = live.next("THREAD_MEMBERS_UPDATE").await;
    assert_eq!(told["removed_member_ids"], json!([number(&other_uuid)]));
    assert_eq!(told["added_members"], json!([]));
    for method in ["PUT", "DELETE"] {
        world.ok(method, &person, Value::Null).await;
    }
    let after = live.until_quiet().await;
    assert!(
        !after.contains(&"THREAD_MEMBERS_UPDATE".into()),
        "{after:?}"
    );
}

#[tokio::test]
async fn a_bot_starts_only_so_many_in_a_row() {
    let (world, limiter, key) = limited_with("private-rate", KEEPER).await;
    leave(&limiter, Class::PrivateThread, &key, 1.0);
    world.private_thread("one").await;
    let path = format!("/channels/{}/threads", world.general);
    let asked = json!({"name": "two", "type": 12});
    assert_eq!(world.call("POST", &path, asked).await.status, 429);
}

/// Who a message in one is for, which mentions and pushes go by.
#[tokio::test]
async fn a_private_threads_people_are_those_let_into_it() {
    let world = World::with("private-whom", KEEPER).await;
    world.private_thread("one").await;
    let made = "SELECT channel_id FROM private_threads";
    let thread: ChannelId = sqlx::query_scalar(made)
        .fetch_one(&world.app.pool)
        .await
        .unwrap();
    let whom = world.app.store.thread_people(thread).await.unwrap();
    let whom = whom.expect("it is a thread");
    assert_eq!(whom.under.to_string(), world.general_uuid);
    let people: Vec<_> = whom.people.iter().map(ToString::to_string).collect();
    assert_eq!(people, std::slice::from_ref(&world.bot_uuid));
}
