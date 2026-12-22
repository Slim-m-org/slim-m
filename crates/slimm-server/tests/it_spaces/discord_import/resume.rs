// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Stopping anywhere and going on: nothing missing, nothing twice.

use std::time::Duration;

use slimm_fake_discord::Spec;
use slimm_server::discord::import::{Check, Options};

use super::world::Side;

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
