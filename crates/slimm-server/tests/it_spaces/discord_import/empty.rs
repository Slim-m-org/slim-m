// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord answers with an empty page for no reason. What is deleted here does not come back, so
//! that must never pass for the end of a channel.

use std::collections::BTreeSet;

use slimm_fake_discord::Spec;
use slimm_server::discord::import::{Check, Options};

use super::world::{Side, about};

fn small() -> Spec {
    Spec {
        messages: 1500,
        people: 30,
        ..Spec::default()
    }
}

fn with(check: Check) -> Options {
    Options {
        check,
        ..Options::default()
    }
}

/// The largest channel, and a thread of one page with more than a few messages.
fn two(side: &Side) -> (u64, u64) {
    let world = side.fake.world();
    let threads = world.channels.iter().filter(|c| c.is_thread());
    let some = threads
        .filter(|c| (10..90).contains(&side.expected(c).len()))
        .max_by_key(|c| c.size);
    (world.channels[6].id, some.unwrap().id)
}

#[tokio::test(flavor = "multi_thread")]
async fn an_empty_answer_during_a_later_copy_deletes_nothing() {
    let side = Side::new("import-empty-later", small()).await;
    side.copy(Options::default()).await;
    let (large, thread) = two(&side);
    let pages = side.held(large).await.len() as u64 / 100;
    assert!(pages > 3);
    for check in [Check::Counts, Check::Quick, Check::Full] {
        for (answers, times) in [(0, 1), (1, 1), (2, 2), (pages, 1), (pages + 1, 1)] {
            side.fake.answer_nothing(large, answers, times);
            side.fake.answer_nothing(thread, answers.min(1), times);
            let report = side.copy(with(check)).await;
            assert!(about(&report, "repaired").is_empty(), "{report:?}");
            side.assert_same().await;
        }
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn an_empty_answer_during_the_first_copy_does_not_end_it() {
    for (n, answers) in [0, 1, 3].into_iter().enumerate() {
        let side = Side::new(&format!("import-empty-first-{n}"), small()).await;
        let (large, thread) = two(&side);
        side.fake.answer_nothing(large, answers, 1);
        side.fake.answer_nothing(thread, answers.min(1), 1);
        // Without a check nothing puts right what the walk leaves out.
        side.copy(with(Check::Off)).await;
        side.assert_same().await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn an_empty_answer_is_not_nothing_new() {
    let side = Side::new("import-empty-news", small()).await;
    side.copy(Options::default()).await;
    let (large, _) = two(&side);
    side.fake.say(large, 3, "news");
    side.fake.answer_nothing(large, 0, 1);
    side.copy(with(Check::Off)).await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_large_channel_that_stays_empty_is_a_question_for_the_owner() {
    let side = Side::new("import-empty-stays", small()).await;
    side.copy(Options::default()).await;
    let (large, _) = two(&side);
    let before = side.held(large).await;
    // Also when its first pages were shown.
    let all_but_a_few = (before.len() as u64 - 1) / 100;
    assert!(before.len() > 300);
    for answers in [0, 2, all_but_a_few] {
        side.fake.answer_nothing(large, answers, 1000);
        let report = side.copy(Options::default()).await;
        assert_eq!(side.held(large).await, before);
        assert_eq!(about(&report, "many_gone").len(), 1, "{report:?}");
        let asked = side.imports().gone(&side.state).await.unwrap();
        assert_eq!(asked[0].messages, before.len() as i64);
    }
    // Shown again, it is no question any more, whichever reading finds out.
    side.fake.answer_nothing(large, 0, 0);
    side.copy(Options::default()).await;
    side.assert_same().await;
    assert!(side.imports().gone(&side.state).await.unwrap().is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_server_that_shows_nothing_at_all_loses_nothing() {
    let side = Side::new("import-empty-all", small()).await;
    side.copy(Options::default()).await;
    let all = side.fake.world().channels.iter().map(|c| c.id);
    let all: Vec<u64> = all.collect();
    for channel in &all {
        side.fake.answer_nothing(*channel, 0, u64::MAX);
    }
    side.begin_agreed().await;
    side.start(Options::default()).await;
    not_believed(&side).await;
    // Still so when it was looked at again: a question for each channel, however little is in it.
    side.imports().start(&side.state, None).await.unwrap();
    let report = side.done().await.report.unwrap().differences;
    side.assert_same().await;
    let asked = side.imports().gone(&side.state).await.unwrap();
    assert!(asked.iter().any(|one| (1..100).contains(&one.messages)));
    // The report has one line for two threads of the same name.
    let names: BTreeSet<&str> = asked.iter().map(|one| one.name.as_str()).collect();
    let told: BTreeSet<&str> = about(&report, "many_gone").into_iter().collect();
    assert_eq!(told, names);
    assert_eq!(about(&report, "nearly_all_gone").len(), 1);
}

async fn not_believed(side: &Side) {
    let paused = side.until(|s| s.state != "running").await;
    let why = paused.problem.unwrap_or_default();
    assert_eq!(paused.state, "paused", "{why}");
    assert!(why.contains("looks like a fault there"), "{why}");
    side.assert_same().await;
    assert!(side.imports().gone(&side.state).await.unwrap().is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_server_that_is_shown_again_goes_on_as_usual() {
    let side = Side::new("import-empty-back", small()).await;
    side.copy(Options::default()).await;
    let all = side.fake.world().channels.iter().map(|c| c.id);
    let all: Vec<u64> = all.collect();
    for channel in &all {
        side.fake.answer_nothing(*channel, 0, u64::MAX);
    }
    side.begin_agreed().await;
    side.start(Options::default()).await;
    not_believed(&side).await;
    for channel in &all {
        side.fake.answer_nothing(*channel, 0, 0);
    }
    let deleted = side.held(all[6]).await[5];
    side.fake.delete(all[6], deleted);
    side.imports().start(&side.state, None).await.unwrap();
    let report = side.done().await.report.unwrap().differences;
    side.assert_same().await;
    assert!(side.imports().gone(&side.state).await.unwrap().is_empty());
    assert!(about(&report, "nearly_all_gone").is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_few_channels_that_stay_empty_are_counted_together() {
    let side = Side::new("import-empty-some", small()).await;
    side.copy(Options::default()).await;
    let world = side.fake.world();
    let threads = world.threads().filter(|c| !side.expected(c).is_empty());
    let mut some: Vec<_> = threads.collect();
    some.sort_by_key(|c| c.size);
    let mut together = 0;
    some.retain(|c| {
        let is_wanted = together <= 100;
        together += side.expected(c).len();
        is_wanted
    });
    let largest = some.iter().map(|c| side.expected(c).len()).max();
    assert!(largest < Some(100) && some.len() > 1, "{largest:?}");
    for channel in &some {
        side.fake.answer_nothing(channel.id, 0, u64::MAX);
    }
    side.copy(Options::default()).await;
    side.assert_same().await;
    // One question for each, however little is in it.
    let asked = side.imports().gone(&side.state).await.unwrap();
    assert_eq!(asked.len(), some.len());
}

#[tokio::test(flavor = "multi_thread")]
async fn what_the_owner_kept_stays_when_more_is_gone_later() {
    let side = Side::new("import-empty-kept", small()).await;
    side.copy(Options::default()).await;
    let (large, _) = two(&side);
    let kept = side.held(large).await;
    side.fake.answer_nothing(large, 0, u64::MAX);
    side.copy(Options::default()).await;
    let question = side.imports().gone(&side.state).await.unwrap().remove(0);
    let imports = side.imports();
    let answer = imports.answer_gone(&side.state, (question.channel, question.question), false);
    answer.await.unwrap();
    for id in &kept {
        side.fake.delete(large, *id);
    }
    side.fake.answer_nothing(large, 0, 0);
    let new = side.fake.say(large, 3, "said later");
    // The made-up server lives in the past, so the answer does as well.
    let up_to = slimm_discord::ids::Snowflake(new).unix_ms() as i64 - 1;
    sqlx::query("UPDATE discord_gone SET up_to = ?")
        .bind(up_to)
        .execute(&side.pool)
        .await
        .unwrap();
    side.copy(Options::default()).await;
    assert_eq!(side.held(large).await.last(), Some(&new));
    side.fake.delete(large, new);
    for _ in 0..2 {
        side.copy(Options::default()).await;
        assert_eq!(side.held(large).await, kept);
        assert!(side.imports().gone(&side.state).await.unwrap().is_empty());
    }
}
