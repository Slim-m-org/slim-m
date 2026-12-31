// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Fetching files from a store that does not say how many it hands out at once.

use slimm_fake_discord::Spec;
use slimm_server::discord::import::Options;
use slimm_server::hub::Event;
use std::time::Duration;

use super::world::{Side, about};

#[tokio::test(flavor = "multi_thread")]
async fn a_store_that_refuses_is_asked_more_slowly_and_every_file_comes() {
    let spec = Spec {
        messages: 3000,
        ..Spec::default()
    };
    let side = Side::new("import-files-refused", spec).await;
    side.fake.faults().change(|plan| plan.files_at_once = 3);
    let report = side.copy(Options::default()).await;
    assert!(about(&report, "file_missing").is_empty(), "{report:?}");
    let progress = side.status().await.progress;
    assert_eq!((progress.files_waiting, progress.files_failed), (0, 0));
    let store = side.fake.faults().file_store();
    let fetched = side.fake.files_served();
    assert_eq!(store.most_at_once, 3, "{store:?}");
    assert!(store.refused > 0, "{store:?}");
    assert!(store.refused * 10 < fetched, "{store:?} of {fetched}");
    assert_eq!(store.too_early, 0, "{store:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn refused_files_never_keep_messages_from_coming() {
    let spec = Spec {
        messages: 2500,
        people: 80,
        ..Spec::default()
    };
    let side = Side::new("import-files-shut", spec).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| {
        plan.no_files = true;
        plan.latency_ms = 10;
    });
    side.start(Options::default()).await;
    let status = side.until(|s| s.state != "running").await;
    assert_eq!(status.state, "paused", "{status:?}");
    assert!(
        status
            .problem
            .unwrap()
            .contains("refusing more file downloads")
    );
    assert!(status.progress.files_waiting > 0);
    side.assert_same().await;
    side.fake.faults().change(|plan| plan.no_files = false);
    side.imports().start(&side.state, None).await.unwrap();
    let report = side.done().await.report.unwrap();
    assert!(
        about(&report.differences, "file_missing").is_empty(),
        "{report:?}"
    );
    assert_eq!(side.status().await.progress.files_waiting, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_long_wait_for_files_is_a_pause_and_not_a_copy_that_runs() {
    let spec = Spec {
        messages: 1000,
        people: 40,
        ..Spec::default()
    };
    let side = Side::new("import-files-long", spec).await;
    side.fake.faults().change(|plan| {
        plan.no_files = true;
        plan.no_files_for = 3600;
    });
    let options = Options {
        avatars: false,
        ..Options::default()
    };
    side.begin_agreed().await;
    side.start(options).await;
    let status = side.until(|s| s.state != "running").await;
    assert_eq!(status.state, "paused", "{status:?}");
    assert!(
        status
            .problem
            .unwrap()
            .contains("refusing more file downloads")
    );
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_long_wait_for_pictures_does_not_hold_the_messages_up() {
    let spec = Spec {
        messages: 1000,
        people: 40,
        ..Spec::default()
    };
    let side = Side::new("import-pictures-long", spec).await;
    side.fake
        .faults()
        .change(|plan| plan.no_pictures_for = 3600);
    let options = Options {
        files: false,
        ..Options::default()
    };
    let report = side.copy(options).await;
    side.assert_same().await;
    let left_out = about(&report, "emoji_left_out");
    assert!(!left_out.is_empty(), "{report:?}");
    assert!(!about(&report, "avatars").is_empty(), "{report:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_full_server_takes_none_of_the_emoji() {
    let mut side = Side::new("import-emoji-no-room", Spec::default()).await;
    side.state.media = side.state.media.clone().with_total_ceiling(Some(1));
    side.begin_agreed().await;
    side.start(Options {
        files: false,
        avatars: false,
        ..Options::default()
    })
    .await;
    let status = side.until(|s| s.state != "running").await;
    assert_eq!(status.state, "paused", "{status:?}");
    assert!(status.problem.unwrap().contains("no room left"));
    assert_eq!(side.count("SELECT COUNT(*) FROM custom_emoji").await, 0);
}

/// The limit is for what people add here; a copied server comes whole.
#[tokio::test(flavor = "multi_thread")]
async fn a_copy_raises_an_emoji_limit_that_is_too_low() {
    let side = Side::new("import-emoji-limit", Spec::default()).await;
    let store = &side.state.store;
    store.set_custom_emoji_limit(1).await.unwrap();
    let report = side.copy(Options::default()).await;
    let there = side.fake.world();
    let all = (there.emoji.len() + there.stickers.len()) as i64;
    let here = side.count("SELECT COUNT(*) FROM custom_emoji").await;
    assert_eq!(
        (here, store.custom_emoji_limit().await.unwrap()),
        (all, all)
    );
    assert!(about(&report, "emoji_left_out").is_empty(), "{report:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copy_tells_everybody_of_its_emoji_once() {
    let side = Side::new("import-emoji-told", Spec::default()).await;
    let mut heard = side.state.hub.subscribe();
    let (tells, mut told) = tokio::sync::mpsc::unbounded_channel();
    tokio::spawn(async move {
        while let Ok(event) = heard.recv().await {
            if let Event::EmojiChanged { in_space } = event {
                tells.send(in_space).ok();
            }
        }
    });
    side.copy(Options::default()).await;
    let first = tokio::time::timeout(Duration::from_secs(5), told.recv()).await;
    assert_eq!(first.ok().flatten(), Some(true));
    assert!(told.try_recv().is_err());
}
