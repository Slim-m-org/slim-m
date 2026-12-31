// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How long a message takes to the other side, with Discord's own limits on.
//!
//! `cargo nextest run --release -E 'test(link_speed)' --run-ignored only --no-capture`

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use slimm_fake_discord::Limits;
use slimm_server::discord::import::{Imports, SourceConfig};
use slimm_server::discord::link::Links;
use slimm_server::hub::{Event, MessageEvent};
use uuid::Uuid;

use super::world::{Linked, small};
use crate::discord_import::world::config;

/// In MiB, as the kernel counts it.
fn memory(line: &str) -> u64 {
    let status = std::fs::read_to_string("/proc/self/status").unwrap();
    let mut words = status.split_whitespace().skip_while(|word| *word != line);
    words.nth(1).unwrap().parse::<u64>().unwrap() / 1024
}

/// So many that none gets more than Discord takes in one.
const CHANNELS: usize = 48;

/// `took` in the order the messages were said.
pub fn report(what: &str, mut took: Vec<Duration>) {
    let slow = took.iter().enumerate().filter(|(_, t)| t.as_millis() > 200);
    let slow: Vec<_> = slow.map(|(n, t)| (n, t.as_millis())).collect();
    println!("{what}: over 200 ms, as (message, ms): {slow:?}");
    took.sort_unstable();
    let at = |part: f64| took[((took.len() - 1) as f64 * part) as usize].as_millis();
    println!(
        "{what}: {} messages, p50 {} ms, p95 {} ms, p99 {} ms, longest {} ms",
        took.len(),
        at(0.5),
        at(0.95),
        at(0.99),
        at(1.0)
    );
}

async fn from_discord(
    (link, channels): (&Linked, &[u64]),
    per_second: u64,
    count: u64,
) -> Vec<Duration> {
    let mut events = link.side.state.hub.subscribe();
    let said: Arc<Mutex<HashMap<Uuid, Instant>>> = Arc::default();
    let waiting = said.clone();
    let ear = tokio::spawn(async move {
        let mut took = Vec::new();
        while took.len() < count as usize {
            if let Ok(Event::Message(MessageEvent::Created { message, .. })) = events.recv().await {
                // The time is written down a moment after the word is said.
                tokio::time::sleep(Duration::from_micros(200)).await;
                let at = waiting.lock().unwrap().get(&message.id.0).copied();
                took.extend(at.map(|at| at.elapsed()));
            }
        }
        took
    });
    let mut clock = tokio::time::interval(Duration::from_micros(1_000_000 / per_second));
    let key = link.side.key().await;
    for n in 0..count {
        clock.tick().await;
        let channel = channels[n as usize % channels.len()];
        let at = Instant::now();
        let id = link.fake().say(channel, 5, &format!("in {per_second} {n}"));
        let id = slimm_discord::ids::Snowflake(id);
        let id = id.imported_uuid(slimm_discord::ids::Kind::Message, &key);
        said.lock().unwrap().insert(id, at);
    }
    let took = tokio::time::timeout(Duration::from_secs(60), ear).await;
    took.expect("every message arrives").unwrap()
}

async fn to_discord(
    (link, channels): (&Linked, &[u64]),
    per_second: u64,
    count: u64,
) -> Vec<Duration> {
    let ann = link
        .member(&format!("ann{per_second}-{}", channels.len()), None)
        .await;
    let mut clock = tokio::time::interval(Duration::from_micros(1_000_000 / per_second));
    let mut waits = tokio::task::JoinSet::new();
    for n in 0..count {
        clock.tick().await;
        let channel = channels[n as usize % channels.len()];
        let text = format!("out {per_second} {n}");
        let at = Instant::now();
        link.say(&ann, channel, &text).await;
        let fake = link.fake().clone();
        waits.spawn(async move {
            while !fake
                .added(channel)
                .iter()
                .any(|added| added.value["content"] == text.as_str())
            {
                assert!(at.elapsed() < Duration::from_secs(300), "{text} never came");
                tokio::time::sleep(Duration::from_millis(2)).await;
            }
            (n, at.elapsed())
        });
    }
    let mut took = waits.join_all().await;
    took.sort_unstable_by_key(|(n, _)| *n);
    took.into_iter().map(|(_, took)| took).collect()
}

#[tokio::test(flavor = "multi_thread")]
#[ignore = "a measurement of about ten minutes"]
async fn link_speed() {
    let limits = Limits {
        off: false,
        ..Limits::default()
    };
    let mut link = Linked::copied_with("link-speed", small(), limits).await;
    let imports = Imports::with(SourceConfig {
        per_second: SourceConfig::default().per_second,
        posts_a_minute: SourceConfig::default().posts_a_minute,
        ..config(&link.side.base)
    });
    link.side.state.discord_links = Links::beside(&imports);
    link.begin().await;
    // What a request to Discord takes from a server in Europe.
    link.fake().faults().change(|plan| plan.latency_ms = 90);
    let make = |n| link.fake().make_channel(0, &format!("speed-{n}"), None);
    let channels: Vec<u64> = (0..CHANNELS).map(make).collect();
    link.settled().await;
    let many = (&link, channels.as_slice());
    // The first message of a channel makes its webhook.
    to_discord(many, 4, CHANNELS as u64).await;
    for (per_second, count) in [(1, 60), (20, 1200)] {
        let took = from_discord(many, per_second, count).await;
        report(&format!("from Discord at {per_second} a second"), took);
        let took = to_discord(many, per_second, count).await;
        report(&format!("to Discord at {per_second} a second"), took);
    }
    let one = (&link, &channels[..1]);
    tokio::time::sleep(Duration::from_secs(60)).await;
    let took = to_discord(one, 5, 25).await;
    report("to Discord, 25 in five seconds in one channel", took);
    tokio::time::sleep(Duration::from_secs(60)).await;
    let took = to_discord(one, 2, 120).await;
    report("to Discord, a minute of 2 a second in one channel", took);
}

/// The same in the mode that Spaces have: everything of Discord, and answers from here.
#[tokio::test(flavor = "multi_thread")]
#[ignore = "a measurement of about five minutes"]
async fn link_speed_of_answers() {
    let limits = Limits {
        off: false,
        ..Limits::default()
    };
    let mut link = Linked::copied_with("link-speed-answers", small(), limits).await;
    link.reach(SourceConfig {
        carries_all: false,
        per_second: SourceConfig::default().per_second,
        posts_a_minute: SourceConfig::default().posts_a_minute,
        ..config(&link.side.base)
    });
    let ann = link
        .member("ann", Some(link.fake().world().people.id(6)))
        .await;
    link.begin().await;
    link.fake().faults().change(|plan| plan.latency_ms = 90);
    let make = |n| link.fake().make_channel(0, &format!("speed-{n}"), None);
    let channels: Vec<u64> = (0..CHANNELS).map(make).collect();
    link.settled().await;
    let many = (&link, channels.as_slice());
    for (per_second, count) in [(1, 60), (20, 1200)] {
        let took = from_discord(many, per_second, count).await;
        report(&format!("from Discord at {per_second} a second"), took);
    }
    let few = &channels[..10];
    for round in ["the first of a channel", "later ones"] {
        let mut took = Vec::new();
        for (n, channel) in few.iter().cycle().take(few.len() * 3).enumerate() {
            let there = link.fake().say(*channel, 5, &format!("{round} {n}?"));
            let copy = link.copy_of(there).await;
            link.until_words(copy, Some(&format!("{round} {n}?"))).await;
            let at = Instant::now();
            link.answer(&ann, *channel, (copy, &format!("{round} {n}!")))
                .await;
            let is_there = || {
                let words = link.words_there(*channel);
                words.iter().any(|w| w.ends_with(&format!("{round} {n}!")))
            };
            while !is_there() {
                assert!(at.elapsed() < Duration::from_secs(60), "{round} {n}");
                tokio::time::sleep(Duration::from_millis(2)).await;
            }
            took.push(at.elapsed());
            if round.starts_with("the first") && took.len() == few.len() {
                break;
            }
        }
        report(&format!("answers to Discord, {round}"), took);
    }
}

/// What was said between the end of a copy and the start of the sync.
#[tokio::test(flavor = "multi_thread")]
#[ignore = "a measurement of about a minute"]
async fn link_gap_speed() {
    let limits = Limits {
        off: false,
        ..Limits::default()
    };
    let mut link = Linked::copied_with("link-gap-speed", small(), limits).await;
    link.reach(SourceConfig {
        carries_all: false,
        per_second: SourceConfig::default().per_second,
        posts_a_minute: SourceConfig::default().posts_a_minute,
        ..config(&link.side.base)
    });
    let names = ["general", "off-topic", "help", "rules", "archive-2019"];
    let channels = names.map(|name| link.channel(name));
    // Half of it in one channel, as people do.
    for n in 0..10_000 {
        let channel = channels[if n % 2 == 0 { 0 } else { 1 + n / 2 % 4 }];
        link.fake().say(channel, 5, &format!("missed {n}"));
    }
    link.fake().faults().change(|plan| plan.latency_ms = 90);
    let before = memory("VmRSS:");
    // It begins by itself as soon as the owner agreed.
    link.agree().await;
    let at = Instant::now();
    let last = link
        .fake()
        .say(channels[0], 5, "the first word that is news");
    let copy = link.copy_of(last).await;
    while link.words(copy).await.is_none() {
        assert!(at.elapsed() < Duration::from_secs(600), "it never came");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    println!(
        "10,000 missed messages: all here after {:.1} s",
        at.elapsed().as_secs_f64()
    );
    println!(
        "memory of this process with the made-up Discord in it: {before} MiB before, {} at most, {} after",
        memory("VmHWM:"),
        memory("VmRSS:")
    );
}
