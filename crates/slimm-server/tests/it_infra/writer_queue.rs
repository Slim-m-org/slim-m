// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Everything that writes shares one connection, first come first served, and nothing goes past it.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::config::Config;
use slimm_server::ids::{ChannelId, InteractionId};
use slimm_server::store::Store;

use crate::support;
use support::app::{TestApp, call_as, register_account, request_json};

/// Far above what a statement takes here, far below what waiting in line for the turn would.
const SOON: Duration = Duration::from_secs(3);

/// No source file runs a statement that writes on the connections that only read.
///
/// SQLite refuses it as well, but only where a test gets there.
#[test]
fn nothing_writes_on_the_reading_connections() {
    let src = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
    let mut files = support::rust_files_under(&src.join("store"));
    files.push(src.join("store.rs"));
    let mut seen = 0;
    let mut offenders = Vec::new();
    for path in files {
        let source = std::fs::read_to_string(&path).expect("read source");
        let code = support::code_only(&source);
        for (at, _) in code.match_indices(".pool)") {
            // Whoever holds the store: a method's `self`, a free function's `store`.
            let holder = |c: char| c.is_alphanumeric() || c == '_' || c == '&';
            let before = code[..at].trim_end_matches(holder).trim_end();
            let function = before.rfind("fn ").unwrap_or(0);
            let query = before.rfind("query").unwrap_or(0);
            // A statement put together at run time is written anywhere above in its function.
            let is_whole = query > function
                && !["AssertSqlSafe", ".build"]
                    .iter()
                    .any(|sign| before[query..].contains(sign));
            let start = if is_whole { query } else { function };
            seen += 1;
            let writes = [
                "INSERT INTO",
                "INSERT OR",
                "UPDATE ",
                "DELETE FROM",
                "REPLACE INTO",
            ];
            let statement = &source[start..at];
            if before.ends_with(".execute(") || writes.iter().any(|word| statement.contains(word)) {
                let line = source[..at].lines().count();
                offenders.push(format!("{}:{line}", path.display()));
            }
        }
    }
    assert!(seen > 400, "the gate looked at {seen} statements only");
    assert!(
        offenders.is_empty(),
        "these write on `pool`, which only reads; use `writer` or `Store::begin_write`: {offenders:?}"
    );
}

#[tokio::test]
async fn the_reading_connections_refuse_a_write() {
    let (store, _guard) = support::new_store("slimm-writer-refused").await;
    let mut tx = store.begin_read().await.unwrap();
    let written = sqlx::query("DELETE FROM users").execute(&mut *tx).await;
    let refused = written.expect_err("a write went past the queue");
    assert!(refused.to_string().contains("readonly"), "{refused}");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn writes_are_stored_in_the_order_they_came() {
    let (store, _guard) = support::new_store("slimm-writer-order").await;
    let turn = store.turn().await.unwrap();
    let order = Arc::new(Mutex::new(Vec::new()));
    let mut waiting = Vec::new();
    for n in 0..12 {
        let (store, order) = (store.clone(), order.clone());
        waiting.push(tokio::spawn(async move {
            // Transactions and single statements stand in the same line.
            if n % 2 == 0 {
                let turn = store.turn().await.unwrap();
                order.lock().unwrap().push(n);
                turn.commit().await.unwrap();
            } else {
                store.create_user(&format!("u{n}"), "U").await.unwrap();
                order.lock().unwrap().push(n);
            }
        }));
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    assert!(order.lock().unwrap().is_empty(), "one did not wait");
    drop(turn);
    for one in waiting {
        one.await.unwrap();
    }
    let order = order.lock().unwrap().clone();
    let turns: Vec<_> = order.iter().filter(|n| *n % 2 == 0).copied().collect();
    assert_eq!(turns, [0, 2, 4, 6, 8, 10]);
    for (place, n) in order.iter().enumerate() {
        // A statement is noted down after it gave its turn back, so its neighbour may be quicker.
        assert!(place.abs_diff(*n) <= 1, "{order:?}");
    }
}

#[tokio::test]
async fn reading_and_marking_read_again_wait_for_no_write() {
    let app = TestApp::start("slimm-writer-marks").await;
    let channel = app.general_channel().await;
    let id = uuid::Uuid::now_v7().to_string();
    let message = json!({"id": id, "content": "hello"});
    let sent = format!("/channels/{channel}/messages");
    let (status, _) = app
        .call("POST", &sent, &app.admin.token, Some(message))
        .await;
    assert_eq!(status, StatusCode::OK);

    let channel = ChannelId(channel.parse().unwrap());
    let member = app.member.id;
    let first = app.store.mark_read(member, channel, 1).await.unwrap();
    assert_eq!(first, Some(1));
    let turn = app.store.turn().await.unwrap();
    let again = tokio::time::timeout(SOON, app.store.mark_read(member, channel, 1)).await;
    assert_eq!(again.expect("waited for the turn").unwrap(), None);
    let read = tokio::time::timeout(SOON, app.store.list_channels()).await;
    assert!(!read.expect("waited for the turn").unwrap().is_empty());
    drop(turn);

    app.store.mark_unread(member, channel).await.unwrap();
    let cleared = app.store.mark_read(member, channel, 1).await.unwrap();
    assert_eq!(cleared, Some(1), "a manual mark is still cleared");
}

/// A request that is dropped anywhere in its write leaves the one connection fit for the next.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_dropped_write_leaves_no_transaction_open() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-writer-dropped").await;
    let user = store.create_user("ana", "Ana").await.unwrap();
    store.bootstrap_deployment(user.id).await.unwrap();
    for n in 0..400u64 {
        let one = store.clone();
        let write = tokio::spawn(async move {
            match n % 3 {
                0 => drop(one.turn().await),
                1 => drop(one.create_user(&format!("u{n}"), "U").await),
                _ => drop(one.open_session(user.id, "cli").await),
            }
        });
        tokio::time::sleep(Duration::from_micros(n * 7 % 900)).await;
        write.abort();
    }
    let next = tokio::time::timeout(SOON, store.create_user("last", "Last")).await;
    next.expect("the writer never came back").unwrap();
    // From outside: neither the lock nor anything unsaved was left behind.
    let held = tokio::time::timeout(SOON, pool.begin_with("BEGIN IMMEDIATE")).await;
    let mut held = held.expect("the lock is still held").unwrap();
    let last: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM users WHERE username = 'last'")
        .fetch_one(&mut *held)
        .await
        .unwrap();
    assert_eq!(last, 1);
}

/// Whoever waited the whole time is told to come back, and nothing of theirs was stored.
#[tokio::test]
async fn a_send_that_waited_too_long_is_told_so_and_can_be_repeated() {
    let (path, _guard) = support::TestDbGuard::new("slimm-writer-late");
    let config = Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..Config::default()
    };
    let opened = slimm_server::db::connect(&config).await.unwrap();
    let options = opened.connect_options().as_ref().clone();
    let impatient = opened.options().clone();
    let store = Store::new(
        impatient
            .acquire_timeout(Duration::from_millis(300))
            .connect_lazy_with(options),
    );
    let admin = register_account(&store, "admin").await;
    store.bootstrap_deployment(admin.id).await.unwrap();
    let router = support::app::router(store.clone());
    let channel = support::app::general_channel_id(&store).await;
    let uri = format!("/channels/{channel}/messages");
    let message = json!({"id": uuid::Uuid::now_v7().to_string(), "content": "hello"});

    let turn = store.turn().await.unwrap();
    let late = request_json("POST", &uri, &admin.token, message.clone());
    let late = tower::ServiceExt::oneshot(router.clone(), late)
        .await
        .unwrap();
    assert_eq!(late.status(), StatusCode::SERVICE_UNAVAILABLE);
    let said = support::app::json_body(late).await;
    assert_eq!(said["error"], "server busy, retry shortly");
    drop(turn);

    let (status, sent) = call_as(&router, "POST", &uri, &admin.token, Some(message)).await;
    assert_eq!(status, StatusCode::OK, "{sent}");
    assert_eq!(sent["seq"], 1, "the first try was stored after all");
}

#[tokio::test]
async fn a_judge_is_refused_at_once() {
    let (store, _guard) = support::new_store("slimm-writer-judge").await;
    let turn = store.turn().await.unwrap();
    let nothing = InteractionId(uuid::Uuid::now_v7());
    let written = tokio::time::timeout(SOON, turn.store().mark_interaction_answered(nothing)).await;
    assert!(written.expect("queued behind its own turn").is_err());
}

#[tokio::test]
async fn a_closed_store_has_nothing_open() {
    let (path, _guard) = support::TestDbGuard::new("slimm-writer-closed");
    let config = Config {
        port: 0,
        database_path: path.clone(),
        hash_concurrency: 2,
        ..Config::default()
    };
    let store = Store::new(slimm_server::db::connect(&config).await.unwrap());
    store.create_user("ana", "Ana").await.unwrap();
    let turn = store.turn().await.unwrap();
    turn.store().list_channels().await.unwrap();
    drop(turn);
    store.close().await;
    // The last connection to close takes the log with it.
    let log = std::path::PathBuf::from(format!("{path}-wal"));
    assert!(!log.exists(), "a connection is still open");
    assert!(store.ping().await.is_err());
}
