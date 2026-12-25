// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Stopping anywhere and going on: nothing missing, nothing twice.

use std::time::Duration;

use slimm_fake_discord::Spec;
use slimm_server::discord::import::{Check, Imports, Options, SourceConfig, expire, spawn_resume};
use uuid::Uuid;

use super::world::{Side, config};

fn middle() -> Spec {
    Spec {
        messages: 2500,
        people: 80,
        ..Spec::default()
    }
}

fn full() -> Options {
    Options {
        check: Check::Full,
        ..Options::default()
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_process_that_dies_at_any_point_loses_nothing() {
    let mut side = Side::new("import-dies", middle()).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 5);
    side.start(Options::default()).await;
    let mut deaths = 0;
    for wait in [40, 90, 150, 60, 200, 120, 80, 250, 170, 110] {
        tokio::time::sleep(Duration::from_millis(wait)).await;
        if side.status().await.state != "running" {
            break;
        }
        side.restarted().await;
        side.imports().start(&side.state, None).await.unwrap();
        deaths += 1;
    }
    println!("died {deaths} times");
    assert!(deaths > 3);
    side.done().await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn pause_and_resume() {
    let side = Side::new("import-pause", middle()).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 20);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 200).await;
    assert_eq!(
        side.imports().pause(&side.state).await.unwrap().state,
        "paused"
    );
    tokio::time::sleep(Duration::from_millis(100)).await;
    let held = side.count("SELECT COUNT(*) FROM messages").await;
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(side.count("SELECT COUNT(*) FROM messages").await, held);
    side.imports().start(&side.state, None).await.unwrap();
    side.done().await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_cancelled_copy_is_picked_up_by_the_next() {
    let side = Side::new("import-cancel", middle()).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 20);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 200).await;
    side.imports().cancel(&side.state).await.unwrap();
    side.fake.faults().change(|plan| plan.latency_ms = 0);
    side.begin_agreed().await;
    side.start(Options::default()).await;
    side.done().await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn errors_and_cut_connections_leave_no_hole() {
    let side = Side::new("import-faults", middle()).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| {
        plan.error_every = 7;
        plan.cut_every = 11;
    });
    side.start(Options::default()).await;
    side.done().await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn messages_that_come_and_go_during_the_walk_end_up_right() {
    let side = Side::new("import-moving", middle()).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 15);
    side.start(full()).await;
    side.until(|s| s.progress.messages > 200).await;
    let world = side.fake.world();
    let general = &world.channels[6];
    let there = side.fake.visible(general);
    let (oldest, newest) = (*there.iter().min().unwrap(), *there.iter().max().unwrap());
    side.fake.delete(general.id, oldest);
    side.fake.delete(general.id, newest);
    for n in 0..5 {
        side.fake.say(general.id, 2, &format!("late line {n}"));
    }
    side.done().await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn no_cleaning_up_takes_what_was_copied() {
    let side = Side::new("import-sweeps", middle()).await;
    let store = &side.state.store;
    // Everything copied is far older than this Space keeps its own.
    store.set_message_retention_days(1).await.unwrap();
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 10);
    side.start(Options::default()).await;
    let mut swept = 0;
    while side.status().await.state == "running" {
        swept += store.sweep_message_retention().await.unwrap().pruned.len();
        store.sweep_orphaned_attachments().await.unwrap();
        store.sweep_canvas_ops().await.unwrap();
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    side.done().await;
    swept += store.sweep_message_retention().await.unwrap().pruned.len();
    assert_eq!(swept, 0);
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn counting_finds_what_was_deleted_without_reading_everything_again() {
    let spec = Spec {
        messages: 20_000,
        people: 200,
        ..Spec::default()
    };
    let side = Side::new("import-counting", spec).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 5);
    side.start(Options {
        files: false,
        avatars: false,
        ..Options::default()
    })
    .await;
    let world = side.fake.world();
    let general = &world.channels[6];
    let there = side.fake.visible(general);
    let reached = there[there.len() / 2];
    loop {
        let left = side.held(general.id).await;
        if left.first().is_some_and(|oldest| *oldest < reached) {
            break;
        }
        assert_eq!(side.status().await.state, "running");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    // Both are copied already, so only a comparison can notice.
    side.fake.delete(general.id, reached);
    side.fake.delete(general.id, there[there.len() - 40]);
    side.done().await;
    side.assert_same().await;
    let pages: u64 = side
        .fake
        .asked()
        .iter()
        .filter(|(route, _)| route.ends_with("/messages"))
        .map(|(_, count)| count)
        .sum();
    let once = (world
        .channels
        .iter()
        .map(|c| c.size.div_ceil(100))
        .sum::<u64>())
        + 60;
    assert!(pages < once + 60, "{pages} pages for {once}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_database_that_is_busy_for_too_long_does_not_stop_the_copy() {
    let side = Side::new("import-busy", middle()).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 20);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 200).await;
    // Longer than a statement waits for its turn.
    let hog = side.pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
    tokio::time::sleep(Duration::from_millis(5600)).await;
    hog.rollback().await.unwrap();
    side.done().await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copy_that_cannot_go_on_after_a_restart_does_not_say_it_runs() {
    let mut side = Side::new("import-no-token", middle()).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 20);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 0).await;
    side.restarted().await;
    sqlx::query("UPDATE discord_imports SET token = NULL")
        .execute(&side.pool)
        .await
        .unwrap();
    assert_eq!(side.status().await.state, "running");
    spawn_resume(side.state.clone());
    side.until(|s| s.state == "paused").await;
}

#[tokio::test(flavor = "multi_thread")]
async fn nobody_waits_for_the_state_while_a_copy_connects() {
    let mut side = Side::new("import-slow-connect", middle()).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 20);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 0).await;
    side.imports().pause(&side.state).await.unwrap();
    side.restarted().await;
    side.fake.faults().change(|plan| plan.latency_ms = 3000);
    let state = side.state.clone();
    let starting = tokio::spawn(async move { state.discord_imports.start(&state, None).await });
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(side.status().await.state, "paused");
    assert!(!starting.is_finished());
    side.fake.faults().change(|plan| plan.latency_ms = 0);
    starting.await.unwrap().unwrap();
    side.done().await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copy_rests_when_the_owner_could_not_stop_it() {
    let mut side = Side::new("import-no-line", middle()).await;
    // Discord's first answer to a heartbeat is due after 41 seconds.
    side.state.discord_imports = Imports::with(SourceConfig {
        silent_after: Duration::from_secs(2),
        ..config(&side.base)
    });
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 500);
    side.start(Options::default()).await;
    let status = side.until(|s| s.state != "running").await;
    assert_eq!(status.state, "paused");
    assert!(status.problem.unwrap().contains("could not stop"));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copy_nobody_goes_on_with_ends_and_its_token_goes() {
    const DAY: i64 = 24 * 60 * 60 * 1000;
    let side = Side::new("import-expires", middle()).await;
    let rests_for = async |days: i64| {
        sqlx::query(
            "UPDATE discord_imports SET updated_at = updated_at - ? WHERE token IS NOT NULL",
        )
        .bind(days * DAY)
        .execute(&side.pool)
        .await
        .unwrap();
        expire(&side.state).await.unwrap()
    };
    let tokens = "SELECT COUNT(*) FROM discord_imports WHERE token IS NOT NULL";
    side.begin().await;
    assert!(!rests_for(13).await);
    assert_eq!(side.count(tokens).await, 1);
    // Asking for another code is a sign of life.
    side.imports().renew_code(&side.state).await.unwrap();
    assert!(!rests_for(13).await);
    assert!(rests_for(2).await, "waiting for the owner");
    assert_eq!(side.count(tokens).await, 0);

    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 20);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 500).await;
    assert!(!rests_for(15).await, "somebody works on it");
    side.imports().halt().await;
    assert!(!rests_for(15).await, "it goes on when the server is back");
    side.imports().start(&side.state, None).await.unwrap();
    side.imports().pause(&side.state).await.unwrap();
    let here = side.count("SELECT COUNT(*) FROM messages").await;
    assert!(here > 500);
    assert!(rests_for(15).await, "paused");
    let status = side.status().await;
    assert_eq!(status.state, "failed");
    assert!(status.problem.unwrap().contains("token was deleted"));
    assert_eq!(side.count(tokens).await, 0);
    assert_eq!(side.count("SELECT COUNT(*) FROM messages").await, here);

    side.fake.faults().change(|plan| plan.latency_ms = 0);
    side.copy(Options::default()).await;
    side.assert_same().await;
}

/// A copy that began with an older version may have left two roles with one number.
#[tokio::test(flavor = "multi_thread")]
async fn a_copy_goes_on_with_a_number_for_every_role() {
    let mut side = Side::new("import-old-twins", Spec::default()).await;
    side.begin_agreed().await;
    side.restarted().await;
    let ms = 1_700_000_000_000_i64;
    for n in [0_i64, 1] {
        let low = (0b10_u128 << 62) | ((n as u128) << 30);
        let id = Uuid::from_u128(((ms as u128) << 80) | (7 << 76) | low);
        let row = "INSERT INTO roles (id, name, permissions, is_everyone, position, created_at)
                   VALUES (?, ?, 0, 0, ?, ?)";
        let row = sqlx::query(row).bind(id).bind(format!("old {n}"));
        let row = row.bind(100 + n).bind(ms + n);
        row.execute(&side.pool).await.unwrap();
    }
    let own = "SELECT COUNT(*) FROM discord_id_overrides";
    let before = side.count(own).await;
    spawn_resume(side.state.clone());
    let settled = async {
        while side.count(own).await == before {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    };
    let settled = tokio::time::timeout(Duration::from_secs(20), settled).await;
    settled.expect("the twins still share a number");
}
