// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A welcome rewrite that fails never keeps an account open, and never half closes one:
//! SQLite may end the whole transaction on such a failure, not only the statement.

use axum::Router;
use axum::http::StatusCode;
use serde_json::json;
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::store::{DeleteAccountError, NewMessage, welcome_message_id};
use sqlx::SqlitePool;

use super::space_welcome::join;
use super::space_welcome_deletion_edges::{contents, joined, set_template};
use crate::support;
use support::app::call_as as call;
use support::overwrite_harness::{app, general_channel_id, register};

#[tokio::test]
async fn a_rewrite_that_fails_does_not_stop_the_deletion() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-welcome-failing").await;
    let (root, root_id) = register(&store, "root").await;
    let general = general_channel_id(&store).await;
    let router = app(store.clone());
    set_template(&router, &root, &general, "hi {user}").await;
    let sam = joined(&router, &store, &root, "sam").await;
    let root_id = UserId(root_id.parse().unwrap());
    store.set_nickname(sam, "Sammy", root_id).await.unwrap();
    sqlx::query(
        "CREATE TRIGGER boom BEFORE UPDATE OF content ON messages
         BEGIN SELECT RAISE(ABORT, 'boom'); END",
    )
    .execute(&pool)
    .await
    .unwrap();

    store.delete_account(sam).await.unwrap();

    assert!(store.user_profile(sam).await.unwrap().is_none());
    assert_eq!(contents(&router, &root, &general).await, ["hi @sam"]);
    let ops = store
        .message_ops_since(ChannelId(general.parse().unwrap()), 0, 100)
        .await
        .unwrap();
    assert!(ops.ops.is_empty(), "the failed part is rolled back whole");
    let kept: Option<String> =
        sqlx::query_scalar("SELECT reason FROM moderation_audit_log WHERE action = 'nickname_set'")
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(kept, None, "the rest of the deletion went on");
}

const ROLLS_BACK: &str = "CREATE TRIGGER boom BEFORE UPDATE OF content ON messages
     BEGIN SELECT RAISE(ROLLBACK, 'boom'); END";

/// Whether the user is tombstoned, and their unrevoked sessions, devices and pending purges.
async fn state(pool: &SqlitePool, who: UserId) -> [i64; 4] {
    let mut counts = [0; 4];
    for (slot, sql) in counts.iter_mut().zip([
        "SELECT count(*) FROM users WHERE id = ? AND deleted_at IS NOT NULL",
        "SELECT count(*) FROM sessions WHERE user_id = ? AND revoked_at IS NULL",
        "SELECT count(*) FROM devices WHERE user_id = ?",
        "SELECT count(*) FROM account_purges WHERE user_id = ?",
    ]) {
        *slot = sqlx::query_scalar(sql)
            .bind(who)
            .fetch_one(pool)
            .await
            .unwrap();
    }
    counts
}

async fn assert_token_refused(router: &Router, token: &str, channel: &str) {
    let messages = format!("/channels/{channel}/messages");
    for path in ["/me", messages.as_str()] {
        let (status, body) = call(router, "GET", path, token, None).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "GET {path}: {body}");
    }
    let message = json!({ "id": MessageId::generate().0.to_string(), "content": "still here" });
    let (status, body) = call(router, "POST", &messages, token, Some(message)).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED, "{body}");
}

#[tokio::test]
async fn a_failure_that_ends_the_transaction_still_closes_the_whole_account() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-welcome-rolled-back").await;
    let (root, _) = register(&store, "root").await;
    let general = general_channel_id(&store).await;
    let router = app(store.clone());
    set_template(&router, &root, &general, "hi {user}").await;
    let (_, token) = join(&router, &store, &root, "sam").await;
    let (_, me) = call(&router, "GET", "/me", &token, None).await;
    let sam = UserId(me["id"].as_str().unwrap().parse().unwrap());
    sqlx::query(ROLLS_BACK).execute(&pool).await.unwrap();

    store.delete_account(sam).await.unwrap();

    assert_eq!(state(&pool, sam).await, [1, 0, 0, 0]);
    assert_token_refused(&router, &token, &general).await;
    assert_eq!(contents(&router, &root, &general).await, ["hi @sam"]);
}

#[tokio::test]
async fn a_failure_that_ends_the_transaction_leaves_the_last_administrator_untouched() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-welcome-last-admin").await;
    let (root, root_id) = register(&store, "root").await;
    let general = general_channel_id(&store).await;
    let router = app(store.clone());
    let root_id = UserId(root_id.parse().unwrap());
    let author = store.welcome_author().await.unwrap();
    let channel = ChannelId(general.parse().unwrap());
    store
        .send_message(NewMessage::plain(
            channel,
            author,
            welcome_message_id(root_id),
            "hi @root",
        ))
        .await
        .unwrap();
    set_template(&router, &root, &general, "hi {user}").await;
    store.create_account("pat", "Pat", "h").await.unwrap();
    sqlx::query(ROLLS_BACK).execute(&pool).await.unwrap();
    let before = state(&pool, root_id).await;

    let refused = store.delete_account(root_id).await;

    assert!(
        matches!(refused, Err(DeleteAccountError::WouldStrandDeployment)),
        "{refused:?}"
    );
    assert_eq!(state(&pool, root_id).await, before);
    let (status, body) = call(&router, "GET", "/me", &root, None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["username"], "root");
    assert_eq!(contents(&router, &root, &general).await, ["hi @root"]);
}

#[tokio::test]
async fn a_broken_search_index_does_not_stop_the_deletion() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-welcome-no-docsize").await;
    let (root, _) = register(&store, "root").await;
    let general = general_channel_id(&store).await;
    let router = app(store.clone());
    set_template(&router, &root, &general, "hi {user}").await;
    let sam = joined(&router, &store, &root, "sam").await;
    sqlx::query("DROP TABLE messages_fts_docsize")
        .execute(&pool)
        .await
        .unwrap();

    store.delete_account(sam).await.unwrap();

    assert_eq!(state(&pool, sam).await, [1, 0, 0, 0]);
}
