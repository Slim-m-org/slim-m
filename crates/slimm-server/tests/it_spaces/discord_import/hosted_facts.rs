// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the host learns of a Space before it takes one away: whether anybody else was ever in it,
//! and whether anything was written that no copy brings back.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_fake_discord::Spec;
use slimm_server::ids::{ChannelId, UserId};

use super::api::{ask, owner};
use super::claims::{busiest, links, until, written_by};
use super::hosted::{MOVE, host, hosted, wish};
use super::removal::say;
use super::world::Side;

async fn facts(side: &Side) -> (i64, bool) {
    let (status, said) = host(side, "GET", MOVE, Value::Null).await;
    assert_eq!(status, StatusCode::OK, "{said}");
    let others = said["others_ever"].as_i64();
    let written = said["is_written_in"].as_bool();
    (
        others.expect("others_ever"),
        written.expect("is_written_in"),
    )
}

async fn copied(prefix: &str) -> Side {
    let side = hosted(prefix, 1500).await;
    side.state.store.settle_space_owner().await.unwrap();
    host(&side, "POST", MOVE, wish(&side, "none")).await;
    side.done().await;
    side
}

async fn some_channel(side: &Side) -> ChannelId {
    let newest = "SELECT channel_id FROM messages ORDER BY fts_rowid DESC LIMIT 1";
    let found = sqlx::query_scalar(newest).fetch_one(&side.pool).await;
    found.unwrap()
}

async fn person(side: &Side, name: &str) -> UserId {
    let made = side.state.store.create_user(name, name).await;
    made.unwrap().id
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copy_alone_is_nobody_and_nothing() {
    let side = hosted("import-facts-copy", 1500).await;
    side.state.store.settle_space_owner().await.unwrap();
    assert_eq!(facts(&side).await, (0, false));
    host(&side, "POST", MOVE, wish(&side, "none")).await;
    side.done().await;
    assert!(side.count("SELECT COUNT(*) FROM messages").await > 1000);
    assert_eq!(facts(&side).await, (0, false));
    // The server says hello to whoever comes, in a channel of the copy.
    let greeter = side.state.store.welcome_author().await.unwrap();
    say(&side, greeter, some_channel(&side).await, "hello").await;
    assert_eq!(facts(&side).await, (0, false));
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_was_here_once_counts_for_good() {
    let side = copied("import-facts-others").await;
    let store = &side.state.store;
    let bot = person(&side, "helper").await;
    let hook = person(&side, "hook").await;
    for (who, column) in [(bot, "is_bot"), (hook, "is_webhook")] {
        let sql = format!("UPDATE users SET {column} = 1 WHERE id = ?");
        let made = sqlx::query(sqlx::AssertSqlSafe(sql)).bind(who);
        made.execute(&side.pool).await.unwrap();
    }
    assert_eq!(facts(&side).await, (0, false));

    let (waits, removed, left) = (
        person(&side, "waits").await,
        person(&side, "removed").await,
        person(&side, "left").await,
    );
    for (sql, who) in [
        (
            "INSERT INTO pending_members (user_id, since) VALUES (?, 1)",
            waits,
        ),
        (
            "INSERT INTO space_removals (user_id, removed_by, removed_at) VALUES (?1, ?1, 1)",
            removed,
        ),
        ("UPDATE users SET deleted_at = 1 WHERE id = ?", left),
    ] {
        sqlx::query(sql)
            .bind(who)
            .execute(&side.pool)
            .await
            .unwrap();
    }
    assert_eq!(facts(&side).await, (3, false));

    // With another owner the first one is somebody else as well.
    let heir = person(&side, "heir").await;
    let passed = sqlx::query("UPDATE space_settings SET owner_id = ?").bind(heir);
    passed.execute(&side.pool).await.unwrap();
    assert_eq!(store.space_owner().await.unwrap(), Some(heir));
    assert_eq!(facts(&side).await, (4, false));
}

#[tokio::test(flavor = "multi_thread")]
async fn one_word_of_the_owner_is_enough_and_stays_so_when_it_is_deleted() {
    let side = copied("import-facts-word").await;
    let word = say(&side, side.admin, some_channel(&side).await, "first").await;
    assert_eq!(facts(&side).await, (0, true));
    let gone = sqlx::query("UPDATE messages SET deleted_at = 1, content = '' WHERE id = ?");
    gone.bind(word).execute(&side.pool).await.unwrap();
    assert_eq!(facts(&side).await, (0, true));
}

#[tokio::test(flavor = "multi_thread")]
async fn what_somebody_claimed_was_still_only_copied() {
    let side = copied("import-facts-claim").await;
    let (discord, _, messages) = busiest(&side).await;
    links(&side, side.admin, discord).await;
    until(async || written_by(&side, side.admin).await == messages).await;
    assert_eq!(facts(&side).await, (0, false));
    // Below all that they claimed, as a message that was here before the copy is.
    let own = say(&side, side.admin, some_channel(&side).await, "mine").await;
    let lowest = "UPDATE messages SET fts_rowid = -5 WHERE id = ?";
    sqlx::query(lowest)
        .bind(own)
        .execute(&side.pool)
        .await
        .unwrap();
    assert_eq!(facts(&side).await, (0, true));
}

#[tokio::test(flavor = "multi_thread")]
async fn the_words_of_a_deleted_account_still_count() {
    let side = copied("import-facts-deleted").await;
    let sam = person(&side, "sam").await;
    let word = say(&side, sam, some_channel(&side).await, "bye").await;
    for (sql, id) in [
        ("UPDATE users SET deleted_at = 1 WHERE id = ?", sam.0),
        ("UPDATE messages SET author_id = NULL WHERE id = ?", word.0),
    ] {
        sqlx::query(sql).bind(id).execute(&side.pool).await.unwrap();
    }
    assert_eq!(facts(&side).await, (1, true));
}

#[tokio::test(flavor = "multi_thread")]
async fn the_owner_sees_that_the_bot_is_the_hosts_also_after_the_end() {
    let side = hosted("import-facts-bot", 300).await;
    let mine = owner(&side).await;
    let is_of_host = async || {
        let (_, said) = ask(&side, &mine, ("GET", "/discord-import"), Value::Null).await;
        said["import"]["bot_of_host"].clone()
    };
    host(&side, "POST", MOVE, wish(&side, "none")).await;
    assert_eq!(is_of_host().await, json!(true));
    side.done().await;
    assert_eq!(is_of_host().await, json!(true));
    // The next copy is with a bot of the owner's own, and what they send does not say otherwise.
    let own = Side::new(
        "import-facts-own-bot",
        Spec {
            messages: 300,
            ..Spec::default()
        },
    )
    .await;
    let mine = owner(&own).await;
    own.begin_agreed().await;
    let start = json!({ "options": { "hosted": true } });
    let (status, said) = ask(&own, &mine, ("POST", "/discord-import/start"), start).await;
    assert_eq!(
        (status, &said["bot_of_host"]),
        (StatusCode::OK, &json!(false)),
        "{said}"
    );
}
