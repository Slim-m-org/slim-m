// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Moving very many reactions to another key happens in short steps, and until it is over the
//! old name belongs to nobody else.

use std::time::Duration;

use slimm_server::ids::EmojiId;
use slimm_server::store::{CreateEmojiError, Store};
use sqlx::SqlitePool;

use crate::support;

const MANY: i64 = 2600;

/// Reactions of one person each on a message of its own, which rise with time.
async fn react(pool: &SqlitePool, key: &str, count: i64) {
    let mut conn = pool.acquire().await.unwrap();
    let off = sqlx::query("PRAGMA foreign_keys = OFF");
    off.execute(&mut *conn).await.unwrap();
    sqlx::query(
        "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < ?1)
         INSERT INTO reactions (message_id, user_id, emoji, created_at)
         SELECT unhex(printf('%032x', x)), unhex(printf('%032x', 7)), ?2, x FROM c",
    )
    .bind(count)
    .bind(key)
    .execute(&mut *conn)
    .await
    .unwrap();
    let on = sqlx::query("PRAGMA foreign_keys = ON");
    on.execute(&mut *conn).await.unwrap();
}

async fn count(pool: &SqlitePool, key: &str) -> i64 {
    sqlx::query_scalar("SELECT COUNT(*) FROM reactions WHERE emoji = ?")
        .bind(key)
        .fetch_one(pool)
        .await
        .unwrap()
}

async fn emoji(store: &Store, name: &str) -> Result<EmojiId, CreateEmojiError> {
    let id = EmojiId::generate();
    let made = store.create_custom_emoji(id, name, &[1; 32], None).await;
    made.unwrap().map(|_| id)
}

async fn world(name: &str) -> (Store, SqlitePool, support::TestDbGuard) {
    let (store, pool, guard) = support::new_store_with_pool(name).await;
    sqlx::query(
        "INSERT INTO attachments (sha256, size, content_type, created_at)
         VALUES (?, 1, 'image/png', 0)",
    )
    .bind(vec![1_u8; 32])
    .execute(&pool)
    .await
    .unwrap();
    (store, pool, guard)
}

#[tokio::test]
async fn all_of_very_many_reactions_follow_and_the_newest_go_first() {
    let (store, pool, _guard) = world("slimm-reaction-moves").await;
    let blob = emoji(&store, "blob").await.unwrap();
    react(&pool, ":blob:", MANY).await;
    let renamed = store.rename_custom_emoji(blob, "wave").await.unwrap();
    assert_eq!(renamed.unwrap().unwrap().name, "wave");
    let newest: String =
        sqlx::query_scalar("SELECT emoji FROM reactions ORDER BY message_id DESC LIMIT 1")
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(newest, ":wave:");

    // The rest follows by itself.
    let all = async {
        while count(&pool, ":wave:").await < MANY {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    };
    tokio::time::timeout(Duration::from_secs(30), all)
        .await
        .expect("they all follow");
    assert_eq!(count(&pool, ":blob:").await, 0);
}

#[tokio::test]
async fn a_name_that_reactions_are_leaving_is_not_given_out() {
    let (store, pool, _guard) = world("slimm-reaction-moves-name").await;
    // As a stop of the server in the middle leaves it.
    react(&pool, ":blob:", MANY).await;
    sqlx::query(
        "INSERT INTO reaction_moves (old_key, new_key, before) VALUES (':blob:', ':wave:', 0)",
    )
    .execute(&pool)
    .await
    .unwrap();
    let wave = emoji(&store, "wave").await.unwrap();
    let other = emoji(&store, "other").await.unwrap();
    let taken = CreateEmojiError::NameTaken;
    assert_eq!(emoji(&store, "blob").await, Err(taken));
    assert_eq!(
        store.custom_emoji_refusal("blob").await.unwrap(),
        Some(taken)
    );
    let renamed = store.rename_custom_emoji(other, "blob").await.unwrap();
    assert_eq!(renamed, Err(taken));

    // Renamed again before the first move is over: they go the whole way.
    store
        .rename_custom_emoji(wave, "hello")
        .await
        .unwrap()
        .unwrap();
    store.finish_reaction_moves().await.unwrap();
    assert_eq!(count(&pool, ":hello:").await, MANY);
    assert!(emoji(&store, "blob").await.is_ok());
    assert_eq!(count(&pool, ":blob:").await, 0);
}

#[tokio::test]
async fn what_is_left_of_another_emoji_goes_and_what_came_after_stays() {
    let (store, pool, _guard) = world("slimm-reaction-moves-left").await;
    react(&pool, ":wave:", MANY).await;
    // The emoji got this name at 2000, and people have used it since.
    sqlx::query("INSERT INTO reaction_moves (old_key, before) VALUES (':wave:', 2000)")
        .execute(&pool)
        .await
        .unwrap();
    store.finish_reaction_moves().await.unwrap();
    assert_eq!(count(&pool, ":wave:").await, MANY - 1999);
}

/// A person who has both keys on a message is counted once, however many there are.
#[tokio::test]
async fn a_repeat_is_dropped_in_every_step() {
    let (store, pool, _guard) = world("slimm-reaction-moves-repeat").await;
    react(&pool, "old", MANY).await;
    react(&pool, "new", MANY - 700).await;
    let moved = store
        .rekey_reactions(|key| (key == "old").then(|| "new".to_owned()))
        .await
        .unwrap();
    assert_eq!(moved, 700);
    assert_eq!(
        (count(&pool, "old").await, count(&pool, "new").await),
        (0, MANY)
    );
}
