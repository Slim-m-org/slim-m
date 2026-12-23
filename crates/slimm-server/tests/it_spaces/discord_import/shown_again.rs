// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord shows messages after all that an answer or an older question had taken for gone.

use std::time::Duration;

use slimm_discord::ids::{Kind, Snowflake};
use slimm_fake_discord::Spec;
use slimm_server::discord::import::{Check, Gone, Options, Refusal};
use slimm_server::ids::MessageId;

use super::world::{Side, about};

fn small() -> Spec {
    Spec {
        messages: 2000,
        people: 40,
        ..Spec::default()
    }
}

fn with(check: Check) -> Options {
    Options {
        check,
        files: false,
        avatars: false,
        identity: false,
        ..Options::default()
    }
}

async fn asked(side: &Side) -> Vec<Gone> {
    side.imports().gone(&side.state).await.unwrap()
}

async fn delete(side: &Side, gone: &Gone) -> Result<(), Refusal> {
    let about = (gone.channel, gone.question);
    side.imports().answer_gone(&side.state, about, true).await
}

async fn carried_out(side: &Side) {
    for _ in 0..1000 {
        if asked(side).await.iter().all(|gone| !gone.is_going) {
            return;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    panic!("still deleting");
}

#[tokio::test(flavor = "multi_thread")]
async fn what_an_answer_deleted_comes_back_when_discord_shows_it() {
    for check in [Check::Quick, Check::Counts] {
        let side = Side::new("import-back", small()).await;
        side.copy(with(check)).await;
        let general = &side.fake.world().channels[6];
        let all = side.held(general.id).await;
        let (by_moderator, by_author) = (all[40], all[60]);
        let id = MessageId(side.id(Kind::Message, by_moderator).await);
        let store = &side.state.store;
        store.delete_message(id, side.admin).await.unwrap();
        side.fake.answer_nothing(general.id, 0, u64::MAX);
        side.copy(with(check)).await;
        let question = asked(&side).await.remove(0);
        side.fake.answer_nothing(general.id, 0, 0);
        assert!(delete(&side, &question).await.is_ok());
        carried_out(&side).await;
        assert!(side.held(general.id).await.is_empty());
        side.fake.delete(general.id, by_author);

        let report = side.copy(with(check)).await;
        let mut left = side.expected(general);
        assert!(!left.contains(&by_author));
        left.retain(|id| *id != by_moderator);
        assert_eq!(side.held(general.id).await, left, "{check:?}");
        let told = report
            .iter()
            .find(|d| d.kind == "repaired" && d.subject == general.name);
        let brought = format!("{} brought back", left.len());
        assert!(told.unwrap().detail.contains(&brought), "{told:?}");
        // From here on it is a channel like any other.
        let report = side.copy(with(check)).await;
        assert_eq!(side.held(general.id).await, left);
        assert!(about(&report, "repaired").is_empty(), "{report:?}");
        assert!(about(&report, "count").is_empty(), "{report:?}");
        let marked = "SELECT COUNT(*) FROM discord_channels WHERE given_up = 1";
        assert_eq!(side.count(marked).await, 0);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_question_is_withdrawn_as_soon_as_discord_shows_anything() {
    let side = Side::new("import-back-while", small()).await;
    side.copy(with(Check::Full)).await;
    let general = &side.fake.world().channels[6];
    side.fake.answer_nothing(general.id, 0, u64::MAX);
    side.copy(with(Check::Full)).await;
    let question = asked(&side).await.remove(0);
    side.fake.answer_nothing(general.id, 0, 0);
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 60);
    side.start(with(Check::Full)).await;
    let read = "SELECT COUNT(*) FROM discord_channels WHERE name = 'general' AND again > 0";
    while side.count(read).await == 0 {
        tokio::time::sleep(Duration::from_millis(3)).await;
    }
    let late = delete(&side, &question).await;
    assert!(matches!(late, Err(Refusal::Conflict(_))));
    side.fake.faults().change(|plan| plan.latency_ms = 0);
    side.done().await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn an_answer_counts_only_for_the_question_it_was_given_to() {
    let side = Side::new("import-back-other", small()).await;
    side.copy(with(Check::Quick)).await;
    let general = &side.fake.world().channels[6];
    side.fake.answer_nothing(general.id, 0, u64::MAX);
    side.copy(with(Check::Quick)).await;
    let only_empty = asked(&side).await.remove(0);
    side.fake.remove_channel(general.id);
    side.copy(with(Check::Quick)).await;
    let deleted = asked(&side).await.remove(0);
    assert!(!only_empty.is_deleted && deleted.is_deleted);
    assert_eq!(only_empty.channel, deleted.channel);
    let old = delete(&side, &only_empty).await;
    assert!(matches!(old, Err(Refusal::Conflict(_))));
    side.assert_same().await;

    // The channel itself was given up, and Discord has it after all.
    assert!(delete(&side, &deleted).await.is_ok());
    carried_out(&side).await;
    assert!(side.held(general.id).await.is_empty());
    side.fake.answer_nothing(general.id, 0, 0);
    side.fake.bring_channel_back(general.id);
    side.copy(with(Check::Quick)).await;
    side.assert_same().await;
    let closed = "SELECT COUNT(*) FROM channels WHERE deleted_at IS NOT NULL";
    assert_eq!(side.count(closed).await, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_tiny_server_loses_nothing_without_an_answer() {
    let tiny = Spec {
        messages: 60,
        ..small()
    };
    let side = Side::new("import-tiny", tiny).await;
    let world = side.fake.world();
    let one = Options {
        channels: Some(vec![Snowflake(world.channels[7].id)]),
        ..with(Check::Quick)
    };
    side.copy(one.clone()).await;
    let here = "SELECT COUNT(*) FROM messages WHERE deleted_at IS NULL";
    let before = side.count(here).await;
    // So few would go without a question if they were not everything.
    assert!((1..=100).contains(&before), "{before}");
    for channel in &world.channels {
        side.fake.answer_nothing(channel.id, 0, u64::MAX);
    }
    side.begin_agreed().await;
    side.start(one).await;
    side.until(|s| s.state == "paused").await;
    side.imports().start(&side.state, None).await.unwrap();
    side.done().await;
    assert_eq!(side.count(here).await, before);
    assert!(!asked(&side).await.is_empty());
}
