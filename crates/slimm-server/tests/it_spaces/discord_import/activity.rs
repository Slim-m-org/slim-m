// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a copy tells of itself while it runs: what it reads, what it finished and what came so far.

use axum::http::StatusCode;
use serde_json::Value;
use slimm_discord::ids::Snowflake;
use slimm_fake_discord::Spec;
use slimm_fake_discord::world::Form;
use slimm_server::discord::import::{Kind, Options, Progress};
use slimm_server::permissions::Permissions;

use super::api::{ask, owner, token_with};
use super::world::{Side, about};

const OWN: &str = "/discord-import";
const FILES_HERE: &str = "SELECT COUNT(*) FROM message_attachments";

fn told(progress: &Progress, kind: Kind) -> Vec<(Option<&str>, i64)> {
    let of_kind = progress.recent.iter().filter(|done| done.kind == kind);
    of_kind
        .map(|done| (done.name.as_deref(), done.count.unwrap()))
        .collect()
}

/// Two channels only, so that nothing is pushed out of the list before somebody looks.
const READ: [&str; 2] = ["off-topic", "help"];

async fn slow(prefix: &str) -> Side {
    let spec = Spec {
        messages: 4000,
        ..Spec::default()
    };
    let side = Side::new(prefix, spec).await;
    side.fake.faults().change(|plan| plan.latency_ms = 15);
    side.begin_agreed().await;
    let all = side.fake.world().channels.iter();
    let wanted = all.filter(|chan| READ.contains(&chan.name.as_str()));
    let channels = Some(wanted.map(|chan| Snowflake(chan.id)).collect());
    let options = Options {
        channels,
        ..Options::default()
    };
    side.start(options).await;
    side
}

#[tokio::test(flavor = "multi_thread")]
async fn a_running_copy_says_what_it_reads_and_what_is_done() {
    let side = slow("import-activity").await;
    let reads = |progress: &Progress| progress.now.iter().any(|one| one.back_to.is_some());
    let early = side.until(|s| reads(&s.progress)).await.progress;
    assert!(early.now.len() <= 3, "{early:?}");
    let world = side.fake.world();
    let of_name = |name: &str| world.channels.iter().find(|chan| chan.name == name);
    for one in &early.now {
        assert_ne!(of_name(&one.channel).unwrap().form, Form::Private);
        if let Some(day) = &one.back_to {
            let at = slimm_discord::time::parse(day).unwrap();
            assert_eq!(slimm_discord::time::iso(at)[..10], day[..], "{day}");
            assert!(
                (1_420_000_000_000..1_800_000_000_000).contains(&at),
                "{day}"
            );
        }
    }
    // Whoever left and only wrote comes with their messages.
    let members = told(&early, Kind::People)[0].1;
    assert!((1..=early.people).contains(&members), "{early:?}");
    assert_eq!(told(&early, Kind::Emojis), [(None, early.emojis)]);
    assert_eq!(told(&early, Kind::Structure), [(None, 2)]);

    let end = side.done().await;
    let (progress, report) = (end.progress, end.report.unwrap());
    assert!(progress.now.is_empty(), "{progress:?}");
    assert_eq!(progress.files_seconds_left, None);
    let mut done = told(&progress, Kind::ChannelDone);
    done.sort_by_key(|(name, _)| name.map(|name| name != READ[0]));
    let mut here = Vec::new();
    for head in READ {
        let id = of_name(head).unwrap().id;
        let family = world.channels.iter();
        let family = family.filter(|chan| chan.id == id || chan.parent == Some(id));
        let mut count = 0;
        for chan in family {
            count += side.held(chan.id).await.len() as i64;
        }
        here.push((Some(head), count));
    }
    assert_eq!(done, here);
    let times: Vec<_> = progress.recent.iter().map(|done| done.at).collect();
    assert!(times.is_sorted_by(|newer, older| newer >= older));
    assert_eq!(progress.people, report.people);
    let roles = "SELECT COUNT(*) FROM roles WHERE is_everyone = 0";
    assert_eq!(progress.roles, side.count(roles).await);
    let emojis = "SELECT COUNT(*) FROM custom_emoji";
    assert_eq!(progress.emojis, side.count(emojis).await);
    let twice = report.differences.iter();
    let twice: i64 = twice
        .filter(|found| found.kind == "same_file_twice")
        .map(|found| found.count)
        .sum();
    assert!(progress.files_done > 0);
    assert_eq!(progress.files_done, side.count(FILES_HERE).await + twice);
    assert!(progress.bytes_done > progress.files_done);
    assert!(about(&report.differences, "file_missing").is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn files_that_wait_for_messages_take_as_long_as_those() {
    let side = slow("import-activity-keeps-up").await;
    side.until(|s| !told(&s.progress, Kind::Emojis).is_empty())
        .await;
    // Pages come slowly from here on, and their files at once.
    side.fake.faults().change(|plan| plan.latency_ms = 3000);
    side.until(|s| s.progress.files_done > 0).await;
    let began = std::time::Instant::now();
    let keeps_up = side.until(|s| {
        let p = &s.progress;
        // With hardly any message left there would be no files to wait for anyway.
        let many_left = p.messages_expected - p.messages > 100;
        let is_told = p.files_seconds_left.is_some();
        many_left && is_told && p.files_seconds_left == p.seconds_left
    });
    keeps_up.await;
    let took = began.elapsed().as_secs();
    assert!(took < 20, "it had to measure a speed first: {took} s");
    side.imports().pause(&side.state).await.unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn a_pause_keeps_the_list_and_a_restart_keeps_the_counts() {
    let mut side = slow("import-activity-pause").await;
    side.until(|s| s.progress.files_done > 20).await;
    side.imports().pause(&side.state).await.unwrap();
    let paused = side.status().await.progress;
    assert!(paused.now.is_empty(), "{paused:?}");
    assert_eq!(told(&paused, Kind::People).len(), 1);
    assert_eq!(paused.files_seconds_left, None);

    side.restarted().await;
    let after = side.status().await.progress;
    assert!(after.recent.is_empty(), "{after:?}");
    let counts = |p: &Progress| (p.files_done, p.bytes_done, p.people, p.roles, p.emojis);
    assert_eq!(counts(&after), counts(&paused));

    // As it is after a copy that an older version began.
    let forgotten = "DELETE FROM discord_objects WHERE kind = 'files_here'";
    sqlx::query(forgotten).execute(&side.pool).await.unwrap();
    let here = side.count(FILES_HERE).await;
    side.imports().start(&side.state, None).await.unwrap();
    let on = side.until(|s| s.progress.files_done > 0).await.progress;
    assert!(on.files_done >= here, "{on:?} {here}");
    let end = side.done().await.progress;
    assert!(end.files_done >= side.count(FILES_HERE).await);
    // It goes through these once more, but they were finished long ago.
    for step in [Kind::Structure, Kind::People, Kind::Emojis] {
        assert_eq!(told(&end, step), [], "{end:?}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn only_the_owner_is_told_and_private_threads_stay_unnamed() {
    let side = slow("import-activity-names").await;
    side.with_keeper().await;
    let lesser = token_with(&side, Permissions::ALL).await;
    let (status, said) = ask(&side, &lesser, ("GET", OWN), Value::Null).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{said}");

    side.until(|s| !told(&s.progress, Kind::ChannelDone).is_empty())
        .await;
    side.imports().pause(&side.state).await.unwrap();
    let mine = owner(&side).await;
    let last = async || {
        let (_, said) = ask(&side, &mine, ("GET", OWN), Value::Null).await;
        let recent = said["import"]["progress"]["recent"].as_array().unwrap();
        let done = recent.iter().find(|it| it["kind"] == "channel_done");
        done.unwrap().clone()
    };
    assert!(last().await["name"].is_string());
    let as_threads = "UPDATE discord_channels SET kind = 12";
    sqlx::query(as_threads).execute(&side.pool).await.unwrap();
    let unnamed = last().await;
    assert!(
        unnamed["name"].is_null() && unnamed["at"].is_i64(),
        "{unnamed}"
    );
}
