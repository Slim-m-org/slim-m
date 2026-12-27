// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `SLIMM_LOG_COPY_SOCKET`: the real server with every commit on a second host first, and without
//! the setting nothing of it.
//!
//! The layer is one per process, so each case runs in a process of its own: the real binary, or
//! this test binary again as `inside::child`.

mod inside;
mod moves;
mod pre_update;
mod rig;
mod sealed;
mod slack;

use std::path::Path;
use std::time::{Duration, Instant};

use log_copy::copy::Fault;
use rig::{Space, call, plain, register, send};
use serde_json::json;
use sqlx::migrate::Migrator;

use crate::support::locks::is_locked_by;
use crate::support::{self, TestDirGuard};

#[tokio::test(flavor = "multi_thread")]
async fn a_server_serves_restarts_and_is_backed_up_while_every_commit_goes_to_the_copy() {
    let space = Space::new("slimm-second-place");
    let mut server = space.start();
    let owner = register(&server).await;
    let sent = futures_util::future::join_all((0..40).map(|k| send(&server, &owner, k))).await;
    assert!(sent.iter().all(|status| *status == 200), "{sent:?}");

    // As the backup container does it: another process with SQLite's own file layer, beside the running server.
    let snapshot = space.dir.join("snapshot.db");
    let live = plain(&space.database()).await;
    let more = tokio::spawn({
        let (server, owner) = (server.address(), owner.clone());
        async move {
            for k in 40..80 {
                assert_eq!(rig::send_to(&server, &owner, k).await, 200);
            }
        }
    });
    sqlx::query("VACUUM INTO ?")
        .bind(snapshot.to_str())
        .execute(&live)
        .await
        .unwrap();
    more.await.unwrap();
    live.close().await;
    let whole: String = sqlx::query_scalar("PRAGMA integrity_check")
        .fetch_one(&plain(&snapshot).await)
        .await
        .unwrap();
    assert_eq!(whole, "ok");
    assert!(is_locked_by(server.pid(), &space.database()));
    assert!(count(&snapshot).await >= 40);

    server.stop();
    assert_eq!(
        space.at_copy("slimm.db").await,
        space.at_home("slimm.db").await
    );
    let server = space.start();
    assert_eq!(send(&server, &owner, 80).await, 200);
    server.kill();
    assert_eq!(count(&space.files_at_copy("slimm.db")).await, 81);
}

async fn count(database: &Path) -> i64 {
    sqlx::query_scalar("SELECT count(*) FROM messages")
        .fetch_one(&plain(database).await)
        .await
        .unwrap()
}

fn written(space: &Space) -> std::time::SystemTime {
    let log = space.dir.join("data/slimm.db-wal");
    std::fs::metadata(log).unwrap().modified().unwrap()
}

/// Once the server writes nothing by itself any more, when it did last.
async fn start_is_over(space: &Space) -> std::time::SystemTime {
    loop {
        let before = written(space);
        tokio::time::sleep(Duration::from_secs(1)).await;
        if written(space) == before {
            return before;
        }
    }
}

async fn newest_migration(database: &Path) -> i64 {
    sqlx::query_scalar("SELECT max(version) FROM _sqlx_migrations")
        .fetch_one(&plain(database).await)
        .await
        .unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn an_older_database_is_put_aside_and_then_migrated_through_the_copy() {
    const OLD: i64 = 222;
    let space = Space::new("slimm-second-place-old");
    let old = support::migration_db::options(space.database().to_str().unwrap());
    let old = support::migration_db::pool(old).await;
    let mut until = Migrator::new(Path::new("./migrations")).await.unwrap();
    until.migrations = until.iter().filter(|m| m.version <= OLD).cloned().collect();
    until.run(&old).await.unwrap();
    let snapshot = space.dir.join("before.db");
    sqlx::query("VACUUM INTO ?")
        .bind(snapshot.to_str())
        .execute(&old)
        .await
        .unwrap();
    old.close().await;

    let mut server = space.start();
    let owner = register(&server).await;
    assert_eq!(send(&server, &owner, 0).await, 200);
    // A server that is stopped does not wait for the copy of what nobody was promised.
    start_is_over(&space).await;
    server.stop();
    let head = newest_migration(&space.files_at_copy("slimm.db")).await;
    assert!(head > OLD);
    assert_eq!(newest_migration(&snapshot).await, OLD);
    assert_eq!(
        space.at_copy("slimm.db").await,
        space.at_home("slimm.db").await
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn what_could_go_past_the_copy_is_refused() {
    let space = Space::new("slimm-second-place-refused");

    let mut away = space.command();
    away.env("SLIMM_LOG_COPY_SOCKET", space.dir.join("nobody"));
    let away = away.output().unwrap();
    // Not a fault of the server: whoever starts it counts no crash.
    let status = away.status;
    assert_eq!(
        status.code(),
        Some(71),
        "a start without the copy: {status}"
    );

    let (elsewhere, _guard) = TestDirGuard::new("slimm-second-place-modules");
    let outside = space
        .command()
        .env("SLIMM_MODULES_DIR", &elsewhere)
        .output();
    let outside = String::from_utf8_lossy(&outside.unwrap().stderr).into_owned();
    assert!(outside.contains("SLIMM_MODULES_DIR has to be"), "{outside}");

    let server = space.start();
    let owner = register(&server).await;
    let tool = space
        .command()
        .args(["clear-totp", "owner"])
        .output()
        .unwrap();
    let text = String::from_utf8_lossy(&tool.stderr).into_owned();
    assert!(
        !tool.status.success() && text.contains("second host"),
        "{text}"
    );
    assert_eq!(
        send(&server, &owner, 0).await,
        200,
        "the tool ended the server's writing"
    );
    let renamed = json!({ "name": "still writing" });
    let (status, _) = call(
        &server.address(),
        "POST",
        "/channels",
        &owner.token,
        Some(renamed),
    )
    .await;
    assert!(status == 200 || status == 400 || status == 422, "{status}");
}

#[tokio::test(flavor = "multi_thread")]
async fn without_a_second_place_changes_are_refused_and_reading_goes_on() {
    let space = Space::new("slimm-second-place-away");
    let server = space.start();
    let owner = register(&server).await;
    assert_eq!(send(&server, &owner, 0).await, 200);
    let address = server.address();
    let ask = |method: &'static str, path: String, body| {
        let (address, token) = (address.clone(), owner.token.clone());
        async move { call(&address, method, &path, &token, body).await }
    };
    let messages = format!("/channels/{}/messages", owner.channel);
    let seen = || async {
        let (status, answer) = ask("GET", messages.clone(), None).await;
        assert_eq!(status, 200, "{answer}");
        answer.to_string().matches("\"content\":\"message ").count()
    };

    let written = || written(&space);
    // What a start still writes would be the one that waits, instead of the message.
    let before = start_is_over(&space).await;
    space.copy.away(true);
    let waits = tokio::spawn({
        let (address, owner) = (address.clone(), owner.clone());
        async move { rig::send_to(&address, &owner, 1).await }
    });
    // Written here and not confirmed: from now on it can only wait, while whoever queues behind it is refused.
    while written() == before {
        tokio::time::sleep(Duration::from_millis(2)).await;
    }
    let queues = tokio::spawn({
        let (address, owner) = (address.clone(), owner.clone());
        async move { rig::send_to(&address, &owner, 1).await }
    });
    let began = Instant::now();
    let name = |name: &str| Some(json!({ "display_name": name }));
    let refusal = loop {
        // Until then it waits like the message, so nobody may wait for its answer.
        let change = ask("PATCH", "/me".into(), name("Later"));
        match tokio::time::timeout(Duration::from_millis(300), change).await {
            Ok((503, refusal)) => break refusal,
            Ok(other) => panic!("{other:?}"),
            Err(_) => assert!(began.elapsed() < Duration::from_secs(20), "never refused"),
        }
    };
    let refused = Instant::now();
    assert_eq!(refusal["code"], "cannot_save_now", "{refusal}");
    assert_eq!(refusal["retry_after_seconds"], 2, "{refusal}");
    for k in 2..30 {
        let began = Instant::now();
        assert_eq!(send(&server, &owner, k).await, 503);
        assert!(began.elapsed() < Duration::from_secs(1), "it waited");
    }
    // Not even who asks was looked up.
    let (status, _) = call(&address, "POST", &messages, "nobody", Some(json!({}))).await;
    assert_eq!(status, 503);
    assert_eq!(queues.await.unwrap(), 503, "behind the one that waits");
    let queued = refused.elapsed();
    assert!(
        queued < Duration::from_secs(4),
        "it queued on for {queued:?}"
    );
    assert_eq!(seen().await, 1);
    let (status, answer) = loop {
        let sync = json!({ "scopes": [] });
        match ask("POST", "/sync".into(), Some(sync)).await {
            (429, _) => tokio::time::sleep(Duration::from_millis(100)).await,
            answer => break answer,
        }
    };
    assert_eq!(status, 200, "{answer}");
    let (status, _) = ask("GET", "/healthz".into(), None).await;
    assert_eq!(status, 200);

    space.copy.away(false);
    // On a busy computer it waited so long that it was told to try again; it is stored all the same.
    let waited = waits.await.unwrap();
    assert!([200, 503].contains(&waited), "{waited}");
    let began = Instant::now();
    while send(&server, &owner, 30).await != 200 {
        assert!(began.elapsed() < Duration::from_secs(20), "still refused");
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert_eq!(seen().await, 3);
    server.kill();
    assert_eq!(count(&space.files_at_copy("slimm.db")).await, 3);
}

/// A copy that is slow and not away, so nothing is refused before it begins.
#[tokio::test(flavor = "multi_thread")]
async fn whoever_queues_too_long_behind_a_slow_copy_hears_to_try_again() {
    let space = Space::new("slimm-second-place-slow");
    let server = space.start();
    let owner = register(&server).await;
    start_is_over(&space).await;
    let main = log_core::DbFile::new("slimm.db").unwrap();
    space.copy.fault(&main, Fault::Late(Duration::from_secs(7)));
    let all = (0..3).map(|k| {
        let (address, owner) = (server.address(), owner.clone());
        async move { rig::send_to(&address, &owner, k).await }
    });
    let mut all = futures_util::future::join_all(all).await;
    all.sort_unstable();
    assert_eq!(all[0], 200, "{all:?}");
    assert_eq!(all[2], 503, "{all:?}");
    assert!(all.iter().all(|it| [200, 503].contains(it)), "{all:?}");
}

/// The app sends again by itself after a 503 and not after the 504 of the request timeout.
#[tokio::test(flavor = "multi_thread")]
async fn a_message_that_waits_long_for_the_copy_is_sent_again_and_stored_once() {
    let space = Space::new("slimm-second-place-late");
    let server = space.start();
    let owner = register(&server).await;
    start_is_over(&space).await;
    let messages = format!("/channels/{}/messages", owner.channel);
    let ask = |method: &'static str, body: Option<serde_json::Value>| {
        let (address, path, token) = (server.address(), messages.clone(), owner.token.clone());
        async move { call(&address, method, &path, &token, body).await }
    };
    let main = log_core::DbFile::new("slimm.db").unwrap();
    space
        .copy
        .fault(&main, Fault::Late(Duration::from_secs(14)));
    let message = json!({ "id": uuid::Uuid::now_v7(), "content": "only once" });

    let began = Instant::now();
    let (status, refusal) = ask("POST", Some(message.clone())).await;
    let took = began.elapsed();
    assert_eq!(status, 503, "after {took:?}: {refusal}");
    assert_eq!(refusal["code"], "cannot_save_now", "{refusal}");
    assert_eq!(refusal["retry_after_seconds"], 2, "{refusal}");
    assert!((7..11).contains(&took.as_secs()), "after {took:?}");
    // The commit still waits, so this one is answered without another wait.
    let began = Instant::now();
    assert_eq!(ask("POST", Some(message.clone())).await.0, 503);
    assert!(began.elapsed() < Duration::from_secs(2), "it waited");

    space.copy.fault(&main, Fault::None);
    let stored = loop {
        let (status, answer) = ask("POST", Some(message.clone())).await;
        match status {
            200 => break answer,
            503 if began.elapsed() < Duration::from_secs(40) => {}
            _ => panic!("{status}: {answer}"),
        }
        tokio::time::sleep(Duration::from_millis(200)).await;
    };
    assert_eq!(stored["id"], message["id"], "{stored}");
    let (_, found) = ask("GET", None).await;
    assert_eq!(found.to_string().matches("only once").count(), 1, "{found}");
    // What was sent the first time is what is there, not a later try.
    let (_, again) = ask("POST", Some(message)).await;
    assert_eq!(
        (&again["seq"], &again["created_at"]),
        (&stored["seq"], &stored["created_at"])
    );
}

#[test]
fn the_pool_and_the_module_files_work_through_the_layer() {
    let space = Space::new("slimm-second-place-inside");
    let out = space.inside("with");
    assert!(out.contains("synchronous 2"), "{out}");
    let runtime = tokio::runtime::Runtime::new().unwrap();
    for file in ["slimm.db", "modules/points.db"] {
        let (copy, home) =
            runtime.block_on(async { (space.at_copy(file).await, space.at_home(file).await) });
        assert_eq!(copy, home, "{file}");
    }
}

#[test]
fn without_the_setting_nothing_changes() {
    let space = Space::new("slimm-second-place-off");
    for blank in ["unset", "blank"] {
        let out = space.inside(blank);
        assert!(out.contains("synchronous 2"), "{blank}: {out}");
    }
    let journals = std::fs::read_dir(space.dir.join("copy")).unwrap();
    let journals: Vec<_> = journals
        .map(Result::unwrap)
        .filter(|it| it.file_name().to_string_lossy().starts_with("journal"))
        .map(|it| it.metadata().unwrap().len())
        .collect();
    assert_eq!(journals, [0]);
}
