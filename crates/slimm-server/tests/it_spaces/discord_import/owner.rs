// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Nothing is read before the owner of the Discord server agreed, nor after that ends.

use slimm_fake_discord::Spec;
use slimm_server::discord::import::{Imports, Options, Refusal};

use super::world::{SPACE, Side, config};

fn small() -> Spec {
    Spec {
        messages: 1500,
        people: 60,
        ..Spec::default()
    }
}

/// Requests that read anything of the server's channels or people.
fn read(side: &Side) -> Vec<String> {
    let asked = side.fake.asked().into_keys();
    asked
        .filter(|path| {
            ["channels", "messages", "members", "threads", "bans"]
                .iter()
                .any(|part| path.contains(part))
        })
        .collect()
}

#[tokio::test(flavor = "multi_thread")]
async fn nothing_is_read_or_copied_before_the_owner_agrees() {
    let side = Side::new("import-owner-first", small()).await;
    side.begin().await;
    assert!(matches!(
        side.imports().start(&side.state, None).await,
        Err(Refusal::Conflict(_))
    ));
    assert!(matches!(
        side.imports().choices(&side.state).await,
        Err(Refusal::Conflict(_))
    ));
    assert_eq!(read(&side), Vec::<String>::new());
}

#[tokio::test(flavor = "multi_thread")]
async fn only_the_owner_with_the_right_code_is_heard() {
    let side = Side::new("import-owner-only", small()).await;
    side.begin().await;
    let (code, _) = side.status().await.code.unwrap();
    let administrator = side.fake.world().people.id(5);
    let other = side.fake.owner();
    for (who, code) in [(administrator, code.as_str()), (other, "AAAA-AAAA")] {
        let answer = side.command(who, code).await;
        assert!(answer["data"]["components"][0].is_null(), "{answer:#}");
        assert_eq!(side.status().await.state, "waiting");
    }
    // The code shown before is worth nothing once there is a new one.
    side.imports().renew_code(&side.state).await.unwrap();
    let answer = side.command(other, &code).await;
    assert!(answer["data"]["components"][0].is_null(), "{answer:#}");
    assert_eq!(read(&side), Vec::<String>::new());
    side.agree().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_change_of_owner_in_the_middle_ends_the_copy_and_drops_the_token() {
    let side = Side::new("import-owner-change", small()).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 30);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 100).await;
    let next = side.fake.world().people.id(5);
    side.fake.give_to(next);
    let status = side.until(|s| s.state == "failed").await;
    assert!(status.problem.is_some());
    let kept = side
        .count("SELECT COUNT(*) FROM discord_imports WHERE token IS NOT NULL")
        .await;
    assert_eq!(kept, 0);
    let held = side.count("SELECT COUNT(*) FROM messages").await;
    tokio::time::sleep(std::time::Duration::from_millis(300)).await;
    assert_eq!(side.count("SELECT COUNT(*) FROM messages").await, held);
    assert!(side.imports().start(&side.state, None).await.is_err());
}

#[tokio::test(flavor = "multi_thread")]
async fn an_owner_who_changed_while_the_space_was_down_is_noticed_at_the_start() {
    let mut side = Side::new("import-owner-restart", small()).await;
    side.begin_agreed().await;
    side.restarted().await;
    side.fake.give_to(side.fake.world().people.id(5));
    assert!(side.imports().start(&side.state, None).await.is_err());
    assert_eq!(side.status().await.state, "failed");
    assert_eq!(side.count("SELECT COUNT(*) FROM messages").await, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn stop_from_the_owner_ends_a_copy_that_rests() {
    let side = Side::new("import-owner-stop", small()).await;
    side.begin_agreed().await;
    side.fake
        .command(side.fake.owner(), "stop", None)
        .await
        .unwrap();
    side.until(|s| s.state == "failed").await;
}

#[tokio::test(flavor = "multi_thread")]
async fn the_owner_is_warned_of_an_address_nobody_vouches_for() {
    for (known, is_warned) in [(None, true), (Some(SPACE), false)] {
        let mut side = Side::new("import-address", small()).await;
        side.state.discord_imports =
            Imports::known_as(config(&side.base), known.map(str::to_owned));
        side.begin().await;
        let status = side.status().await;
        assert_eq!(status.is_settled, !is_warned);
        let answer = side
            .command(side.fake.owner(), &status.code.unwrap().0)
            .await;
        let asked = answer["data"]["content"].as_str().unwrap();
        assert!(asked.contains(SPACE));
        assert_eq!(asked.contains("Check that address yourself"), is_warned);
    }
}
