// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A copy that was cancelled is over, whatever was still on its way to Discord.

use std::time::{Duration, Instant};

use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::{self, Options, Status};
use slimm_server::ids::UserId;

use super::world::Side;

const MESSAGES: &str = "SELECT COUNT(*) FROM messages";

fn some() -> Spec {
    Spec {
        messages: 6000,
        files: false,
        ..Spec::default()
    }
}

/// Nobody listens at Discord, and nothing more is written.
async fn is_quiet(side: &Side) {
    let since = Instant::now();
    while side.fake.sessions() > 0 {
        assert!(since.elapsed().as_secs() < 5, "the bot is still signed in");
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    let here = side.count(MESSAGES).await;
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert_eq!(side.count(MESSAGES).await, here);
}

#[tokio::test(flavor = "multi_thread")]
async fn cancelling_waits_for_nobody_and_nobody_goes_on_after_it() {
    let mut side = Side::new("import-cancel-slow", some()).await;
    side.begin_agreed().await;
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 100).await;
    side.imports().pause(&side.state).await.unwrap();
    side.restarted().await;
    side.fake.faults().change(|plan| plan.latency_ms = 300);
    let pause = || tokio::time::sleep(Duration::from_millis(100));
    let imports = side.imports();
    let look = async { imports.choices(&side.state).await.is_err() };
    let cancel = async {
        pause().await;
        let since = Instant::now();
        imports.cancel(&side.state).await.unwrap();
        since.elapsed()
    };
    let start = async {
        pause().await;
        pause().await;
        imports.start(&side.state, None).await.is_err()
    };
    let (looked, took, started) = tokio::join!(look, cancel, start);
    side.fake.faults().change(|plan| plan.latency_ms = 0);
    is_quiet(&side).await;
    assert_eq!(side.status().await.state, "cancelled");
    assert!(looked && started);
    assert!(took < Duration::from_secs(1), "it waited for {took:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_cancelled_copy_can_be_taken_out_at_once() {
    let side = Side::new("import-cancel-remove", some()).await;
    side.with_keeper().await;
    // The last channel of a Space is only emptied, so it gets one of its own.
    let store = &side.state.store;
    store.create_channel("own", "text").await.unwrap();
    side.begin_agreed().await;
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 300).await;
    let imports = side.imports();
    let name = imports.cancel(&side.state).await.unwrap().guild.unwrap().1;
    imports
        .remove(&side.state, side.admin, &name)
        .await
        .unwrap();
    let since = Instant::now();
    while imports
        .removal(&side.state)
        .await
        .unwrap()
        .unwrap()
        .finished_at
        .is_none()
    {
        assert!(since.elapsed().as_secs() < 60);
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    is_quiet(&side).await;
    assert_eq!(side.count(MESSAGES).await, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn an_agreement_is_not_followed_by_a_new_code() {
    let side = Side::new("import-agreed-code", some()).await;
    side.begin().await;
    let (code, _) = side.status().await.code.unwrap();
    let owner = side.fake.owner();
    let answer = side.command(owner, &code).await;
    let button = &answer["data"]["components"][0]["components"][0]["custom_id"];
    side.fake.faults().change(|plan| plan.latency_ms = 100);
    let said = side.fake.press(owner, button.as_str().unwrap()).await;
    assert!(said.unwrap().to_string().contains("Agreed"));
    assert!(side.imports().renew_code(&side.state).await.is_err());
    side.until(|s| s.state == "ready").await;
    side.start(Options::default()).await;
}

/// The app was closed while it waited for the answer.
#[tokio::test(flavor = "multi_thread")]
async fn a_cancel_nobody_waits_for_is_finished() {
    let side = Side::new("import-cancel-dropped", some()).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 20);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 100).await;
    let writes = side.pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
    let wait = Duration::from_millis(300);
    let asked = tokio::time::timeout(wait, side.imports().cancel(&side.state)).await;
    assert!(asked.is_err(), "it was over before it could be dropped");
    writes.commit().await.unwrap();
    side.until(|s| s.state == "cancelled").await;
    is_quiet(&side).await;
    // Asked again it says the same.
    let again = side.imports().cancel(&side.state).await.unwrap();
    assert_eq!(again.state, "cancelled");
}

#[tokio::test(flavor = "multi_thread")]
async fn pausing_and_starting_at_once_ends_in_one_of_the_two() {
    let side = Side::new("import-pause-start", some()).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 20);
    side.start(Options::default()).await;
    for wait in 0..20 {
        let was = side.status().await.progress.messages;
        let grown = |s: &Status| s.state == "done" || s.progress.messages > was;
        if side.until(grown).await.state == "done" {
            break;
        }
        let start = async {
            tokio::time::sleep(Duration::from_micros(wait * 200)).await;
            side.imports().start(&side.state, None).await
        };
        let _ = tokio::join!(side.imports().pause(&side.state), start);
        if side.status().await.state == "paused" {
            let here = side.count(MESSAGES).await;
            tokio::time::sleep(Duration::from_millis(200)).await;
            assert_eq!(side.count(MESSAGES).await, here, "a paused copy writes on");
            side.imports().start(&side.state, None).await.unwrap();
        }
    }
    side.fake.faults().change(|plan| plan.latency_ms = 0);
    side.done().await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_cancelled_copy_forgets_an_owner_who_was_erased_meanwhile() {
    let side = Side::new("import-cancel-owner", some()).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 20);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 100).await;
    let owner = UserId(side.id(Kind::User, side.fake.owner()).await);
    let known = "SELECT COUNT(*) FROM discord_imports WHERE owner_id IS NOT NULL";
    assert!(import::erase(&side.state, owner).await.unwrap());
    assert_eq!(side.count(known).await, 1, "a running copy needs it");
    side.imports().cancel(&side.state).await.unwrap();
    let since = Instant::now();
    while side.count(known).await > 0 {
        assert!(since.elapsed().as_secs() < 20);
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}
