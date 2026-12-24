// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Somebody from Discord who wants nothing of theirs here.

use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::{self, Options};
use slimm_server::ids::{ChannelId, UserId};

use super::world::Side;

pub async fn copied(prefix: &str) -> Side {
    let spec = Spec {
        messages: 1500,
        people: 40,
        ..Spec::default()
    };
    let side = Side::new(prefix, spec).await;
    side.with_keeper().await;
    side.copy(Options::default()).await;
    side
}

/// Copied messages of a person that anybody can read.
async fn written_by(side: &Side, user: UserId) -> i64 {
    sqlx::query_scalar("SELECT COUNT(*) FROM messages WHERE author_id = ? AND deleted_at IS NULL")
        .bind(user)
        .fetch_one(&side.pool)
        .await
        .unwrap()
}

pub async fn erased(side: &Side, user: UserId) {
    assert!(import::erase(&side.state, user).await.unwrap());
    for _ in 0..1500 {
        let store = &side.state.store;
        if store.user_profile(user).await.unwrap().is_none() {
            return;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    panic!("still here");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_deleted_channel_comes_back_without_whoever_left_meanwhile() {
    let side = copied("import-erase-revived").await;
    let store = &side.state.store;
    let channel = &side.fake.world().channels[7];
    let here = ChannelId(side.id(Kind::Channel, channel.id).await);
    let (who, wrote): (UserId, i64) = sqlx::query_as(
        "SELECT p.user_id, COUNT(*) FROM messages m JOIN imported_people p ON p.user_id = m.author_id
          WHERE m.channel_id = ? AND p.is_webhook = 0 AND p.is_bot = 0
          GROUP BY 1 ORDER BY 2 DESC LIMIT 1",
    )
    .bind(here)
    .fetch_one(&side.pool)
    .await
    .unwrap();
    assert!(store.delete_channel(here).await.unwrap());
    let state = &side.state;
    slimm_server::run_message_retention_sweep_pass(store, &state.media, &state.hub).await;
    erased(&side, who).await;
    side.copy(Options::default()).await;
    let held = side.held(channel.id).await.len();
    assert_eq!(held, side.expected(channel).len() - wrote as usize);
    let words: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM messages WHERE author_id = ? AND content != ''")
            .bind(who)
            .fetch_one(&side.pool)
            .await
            .unwrap();
    assert_eq!(words, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_leaves_while_a_channel_comes_back_is_not_shown_for_a_moment() {
    let side = copied("import-erase-reviving").await;
    let store = &side.state.store;
    let channel = &side.fake.world().channels[7];
    let here = ChannelId(side.id(Kind::Channel, channel.id).await);
    let who: UserId = sqlx::query_scalar(
        "SELECT p.user_id FROM messages m JOIN imported_people p ON p.user_id = m.author_id
          WHERE m.channel_id = ? AND p.is_webhook = 0 AND p.is_bot = 0
          GROUP BY 1 ORDER BY COUNT(*) DESC LIMIT 1",
    )
    .bind(here)
    .fetch_one(&side.pool)
    .await
    .unwrap();
    assert!(store.delete_channel(here).await.unwrap());
    let state = &side.state;
    slimm_server::run_message_retention_sweep_pass(store, &state.media, &state.hub).await;
    // Every message that comes back is written down with it, also when a sweep takes it at once.
    for sql in [
        "CREATE TABLE test_theirs AS SELECT m.id, m.author_id FROM messages m WHERE m.deleted_at IS NOT NULL",
        "CREATE TABLE test_back (author_id BLOB)",
        "CREATE TRIGGER test_back AFTER UPDATE OF deleted_at ON messages
           WHEN OLD.deleted_at IS NOT NULL AND NEW.deleted_at IS NULL
           BEGIN INSERT INTO test_back SELECT author_id FROM test_theirs WHERE id = NEW.id; END",
    ] {
        sqlx::query(sql).execute(&side.pool).await.unwrap();
    }
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 150);
    side.start(Options::default()).await;
    // Who asked to be left out was looked up when the copy began, and is only now and then again.
    side.until(|s| s.phase == "history").await;
    assert!(import::erase(&side.state, who).await.unwrap());
    side.fake.faults().change(|plan| plan.latency_ms = 0);
    side.done().await;
    assert!(side.count("SELECT COUNT(*) FROM test_back").await > 100);
    let shown: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM test_back WHERE author_id = ?")
        .bind(who)
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert_eq!(shown, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_texts_of_others_do_not_keep_the_number() {
    let side = copied("import-erase-mentions").await;
    let (who, number): (UserId, i64) = sqlx::query_as(
        "SELECT p.user_id, p.snowflake FROM imported_people p
          WHERE EXISTS (SELECT 1 FROM imported_message_extras e JOIN messages m ON m.id = e.message_id
                         WHERE instr(e.body, '<@' || p.snowflake || '>') > 0 AND m.author_id != p.user_id)
            AND p.is_webhook = 0 LIMIT 1",
    )
    .fetch_one(&side.pool)
    .await
    .unwrap();
    let named = async |text: String| -> i64 {
        let sql = "SELECT COUNT(*) FROM imported_message_extras WHERE instr(body, ?) > 0";
        let count = sqlx::query_scalar(sql).bind(text);
        count.fetch_one(&side.pool).await.unwrap()
    };
    assert_eq!(named("<@0>".to_owned()).await, 0);
    let topic = "UPDATE discord_channels SET raw = json_set(raw, '$.topic', ?)
        WHERE snowflake = (SELECT MIN(snowflake) FROM discord_channels)";
    let topic = sqlx::query(topic).bind(format!("ask <@{number}>"));
    topic.execute(&side.pool).await.unwrap();
    erased(&side, who).await;
    assert_eq!(named(format!("<@{number}>")).await, 0);
    let channels = "SELECT COUNT(*) FROM discord_channels WHERE instr(raw, ?) > 0";
    let left: i64 = sqlx::query_scalar(channels)
        .bind(number.to_string())
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert_eq!(left, 0, "a channel still tells who they are");
    assert!(named("<@0>".to_owned()).await > 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn two_sweeps_at_once_count_each_message_once() {
    let side = copied("import-erase-twice").await;
    let who: UserId = sqlx::query_scalar(
        "SELECT p.user_id FROM messages m JOIN imported_people p ON p.user_id = m.author_id
          WHERE p.is_webhook = 0 AND NOT EXISTS
                (SELECT 1 FROM message_forwards f JOIN messages o ON o.id = f.message_id WHERE o.author_id = p.user_id)
          GROUP BY 1 ORDER BY COUNT(*) DESC LIMIT 1",
    )
    .fetch_one(&side.pool)
    .await
    .unwrap();
    let all = "SELECT SUM(copied) FROM discord_channels";
    let (before, wrote) = (side.count(all).await, written_by(&side, who).await);
    assert!(wrote > 20);
    let more = || import::sweep(&side.state);
    // Blocked first, so that each of them finds the same messages to delete.
    assert!(import::erase(&side.state, who).await.unwrap());
    let (_, a, b, c) = tokio::join!(erased(&side, who), more(), more(), more());
    for swept in [a, b, c] {
        swept.unwrap();
    }
    // The sweep that `erase` left in the background may be counting its last one.
    for _ in 0..100 {
        if side.count(all).await == before - wrote {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    assert_eq!(side.count(all).await, before - wrote);
}

#[tokio::test(flavor = "multi_thread")]
async fn another_copy_does_not_bring_the_number_back() {
    let side = copied("import-erase-again").await;
    let world = side.fake.world();
    // The topics name this one.
    let id = world.people.id(3);
    let who = UserId(side.id(Kind::User, id).await);
    let kept = async || {
        let sql = "SELECT (SELECT COUNT(*) FROM discord_channels WHERE instr(raw, ?1) > 0),
                          (SELECT COUNT(*) FROM imported_message_extras WHERE instr(body, ?1) > 0)";
        let kept = sqlx::query_as::<_, (i64, i64)>(sql).bind(id.to_string());
        kept.fetch_one(&side.pool).await.unwrap()
    };
    assert_ne!(kept().await, (0, 0));
    erased(&side, who).await;
    assert_eq!(kept().await, (0, 0));
    let channel = world.channels[7].id;
    let said = side
        .fake
        .say(channel, 4, &format!("ask <@{id}> or <@!{id}>"));
    side.copy(Options::default()).await;
    assert!(side.held(channel).await.contains(&said));
    assert_eq!(kept().await, (0, 0));
}
