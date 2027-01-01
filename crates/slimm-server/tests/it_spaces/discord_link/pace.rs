// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A channel where more is said than Discord takes.

use slimm_fake_discord::Limits;
use slimm_server::discord::import::SourceConfig;

use super::world::{Linked, number, small, until};

/// Linked to a server that takes only so many messages at once in a channel.
async fn slow(prefix: &str) -> Linked {
    let limits = Limits {
        burst: 1000.0,
        refill: 1000.0,
        global: 100_000,
        ..Limits::default()
    };
    let mut link = Linked::copied_with(prefix, small(), limits).await;
    link.reach(SourceConfig {
        posts_a_minute: SourceConfig::default().posts_a_minute,
        ..link.side.config.clone()
    });
    link.begin().await;
    link
}

/// The first part of a long text is there, and the second waits for its turn.
#[tokio::test(flavor = "multi_thread")]
async fn a_part_that_waits_does_not_go_once_the_channel_is_closed() {
    let mut link = slow("link-closed-waiting").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    // Said while the link is away, so that nothing waits any shorter on a busy computer.
    link.links().halt().await;
    for n in 0..29 {
        link.say(&ann, general, &format!("line {n}")).await;
    }
    link.say(&ann, general, &"so many words in one line\n".repeat(120))
        .await;
    link.restart().await;
    let parts = || {
        let all = link.words_there(general).into_iter();
        all.filter(|words| words.starts_with("so many")).count()
    };
    until("the first part", async || (parts() == 1).then_some(())).await;
    link.set_mode(general, "off").await;
    link.settled().await;
    assert_eq!(parts(), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_busy_channel_waits_without_asking_too_often() {
    let mut link = slow("link-busy").await;
    let (busy, quiet) = (link.channel("general"), link.channel("off-topic"));
    let ann = link.member("ann", None).await;
    let mut said = Vec::new();
    link.links().halt().await;
    for n in 0..36 {
        said.push(link.say(&ann, busy, &format!("line {n}")).await);
    }
    link.say(&ann, quiet, "not held up").await;
    link.restart().await;
    until("the first thirty", async || {
        (link.new_there(busy).len() >= 30).then_some(())
    })
    .await;
    // Both still wait: one is taken back, the other gets better words.
    link.delete(&ann, (busy, said[34])).await;
    link.rewrite(&ann, (busy, said[35]), "line 35, better")
        .await;
    let quick = link.there(quiet, "not held up").await;
    let last = link.there(busy, "line 35, better").await;
    assert!(number(&quick) < number(&last), "the busy one held it up");
    link.settled().await;

    let there = link.new_there(busy);
    let there: Vec<_> = there.iter().map(|m| m["content"].clone()).collect();
    let mut wanted: Vec<_> = (0..34).map(|n| format!("line {n}")).collect();
    wanted.push("line 35, better".to_owned());
    assert_eq!(there, wanted);
    let posts = link.fake().asked()["webhooks/x"];
    assert_eq!(posts, 36, "none was refused");
}

/// Discord counts from when a message arrived. Here the first one waits for its webhook, and
/// whoever counts from before that asks once too early.
#[tokio::test(flavor = "multi_thread")]
async fn a_slow_start_counts_from_when_the_first_one_arrived() {
    let link = slow("link-slow-start").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    link.fake().faults().change(|plan| plan.latency_ms = 3_000);
    for n in 0..32 {
        link.say(&ann, general, &format!("line {n}")).await;
    }
    until("the webhook", async || {
        (!link.fake().webhooks().is_empty()).then_some(())
    })
    .await;
    link.fake().faults().change(|plan| plan.latency_ms = 0);
    link.there(general, "line 31").await;
    link.settled().await;
    assert_eq!(link.fake().asked()["webhooks/x"], 32, "one was refused");
}
