// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Nothing is read before the owner of the Discord server agreed, nor after that ends.

use std::time::Duration;

use slimm_fake_discord::Spec;
use slimm_server::discord::import::{self, Imports, Options, Refusal, SourceConfig};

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

const STOPPED: &str = "Stopped. Nothing more is read from this server.";

impl Side {
    /// What the bot answers the owner to `/move stop`.
    async fn stop(&self) -> String {
        for _ in 0..40 {
            if let Some(said) = self.fake.command(self.fake.owner(), "stop", None).await {
                return said["data"]["content"].as_str().unwrap().to_owned();
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        panic!("the bot never answered");
    }

    /// Whether the copy is over by now, and so after a restart.
    async fn is_over(&mut self) {
        let status = self.status().await;
        assert_eq!(status.state, "failed");
        assert_eq!(status.problem_code.as_deref(), Some("owner_stopped"));
        self.restarted().await;
        assert!(!import::go_on(&self.state, Duration::ZERO).await);
        assert!(self.imports().start(&self.state, None).await.is_err());
        assert_eq!(self.status().await.state, "failed");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn stop_from_the_owner_ends_a_copy_that_rests() {
    let mut side = Side::new("import-owner-stop", small()).await;
    side.begin_agreed().await;
    assert_eq!(side.stop().await, STOPPED);
    side.is_over().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_stop_right_after_the_button_or_a_restart_is_not_lost() {
    let mut side = Side::new("import-owner-stop-restart", small()).await;
    side.begin_agreed().await;
    side.restarted().await;
    let state = side.state.clone();
    let waking = tokio::spawn(async move { import::go_on(&state, Duration::ZERO).await });
    assert_eq!(side.stop().await, STOPPED);
    waking.await.unwrap();
    side.is_over().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_stop_holds_where_discord_failed_and_nobody_follows_the_agreement() {
    let mut side = Side::new("import-owner-stop-away", small()).await;
    side.state.discord_imports = Imports::with(SourceConfig {
        sign_in_within: Duration::from_millis(1000),
        ..config(&side.base)
    });
    side.begin().await;
    let (code, _) = side.status().await.code.unwrap();
    let asked = side.command(side.fake.owner(), &code).await;
    let button = &asked["data"]["components"][0]["components"][0]["custom_id"];
    // Slower than the Space waits, so that it gives up on the agreement it just got.
    side.fake.faults().change(|plan| plan.latency_ms = 1200);
    side.fake
        .press(side.fake.owner(), button.as_str().unwrap())
        .await;
    side.until(|status| status.state == "ready").await;
    tokio::time::sleep(Duration::from_millis(1100)).await;
    side.fake.faults().change(|plan| plan.latency_ms = 0);
    assert_eq!(side.stop().await, STOPPED);
    side.is_over().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_stop_that_cannot_be_written_down_says_so_and_can_be_repeated() {
    let mut side = Side::new("import-owner-stop-fails", small()).await;
    side.begin_agreed().await;
    let change = async |sql: &str| {
        sqlx::query(sqlx::AssertSqlSafe(sql.to_owned()))
            .execute(&side.pool)
            .await
            .unwrap();
    };
    change(
        "CREATE TRIGGER full BEFORE UPDATE ON discord_imports BEGIN SELECT RAISE(ABORT, 'no'); END",
    )
    .await;
    let said = side.stop().await;
    assert!(said.contains("could not be stopped"), "{said}");
    assert_eq!(side.status().await.state, "ready");
    change("DROP TRIGGER full").await;
    let twice = tokio::join!(side.stop(), side.stop());
    assert_eq!(twice, (STOPPED.to_owned(), STOPPED.to_owned()));
    side.is_over().await;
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
