// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What one message with many texts may cost (decision 0100): each module has a
//! capped share of its own, and a message with more texts than that pays for has
//! the rest looked at together, or is refused.

use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use serde_json::{Value, json};
use slimm_server::ids::ChannelId;
use tracing::Subscriber;
use tracing::field::{Field, Visit};
use tracing_subscriber::Registry;
use tracing_subscriber::layer::{Context, Layer, SubscriberExt};

use super::module_hooks_write_paths::webhook;
use crate::support;
use support::module_hooks_world::{
    HookModule, NEARLY_ALL_FUEL, answering, interceptor, when_sent, when_sent_after,
    when_sent_per_byte,
};
use support::module_world::{World, world};

const SEND: &str = "message.pre_send";
const BANNED: &str = "badword";
/// Full-length runs one module may make on a message, the one on all the rest included; each leaves
/// a little fuel, which pays for one more.
const FULL_RUNS: std::ops::RangeInclusive<i64> = 19..=21;

async fn general(w: &World) -> ChannelId {
    w.store.create_channel("general", "text").await.unwrap().id
}

/// An embed with 40 texts in its fields, the last of them `last`.
fn forty_texts(last: &str) -> Value {
    let field = |n| match n {
        19 => json!({ "name": "name 19", "value": last }),
        _ => json!({ "name": format!("name {n}"), "value": format!("value {n}") }),
    };
    json!({ "fields": (0..20).map(field).collect::<Vec<_>>() })
}

/// A word filter that masks, after using `fills` rounds of work on every text.
async fn install_masker(w: &World, fills: u32) {
    let masked = json!({ "content": "masked" });
    w.install_hook_module(HookModule {
        id: "masker",
        wasm: when_sent_after(fills, BANNED, &masked, &json!({})),
        hooks: vec![interceptor(SEND, "rewrite", &["content"])],
    })
    .await;
}

async fn deliver(w: &World, channel: ChannelId, body: Value) -> Value {
    let path = webhook(w, channel).await;
    let (status, answer) = w.call_json("POST", &path, body).await;
    assert_eq!(status, 200, "{answer}");
    w.list_messages_json(channel).await.remove(0)
}

#[tokio::test(flavor = "multi_thread")]
async fn a_module_pays_for_a_capped_number_of_full_runs_and_none_of_them_is_a_failure() {
    let w = world("slimm-budget-cap").await;
    let channel = general(&w).await;
    install_masker(&w, NEARLY_ALL_FUEL).await;
    deliver(&w, channel, json!({ "embeds": [forty_texts("fine")] })).await;

    let stats = w.store.module_run_stats().await.unwrap();
    let hook = &stats["masker"][0];
    let burned = hook.max_fuel_used;
    assert!((9_500_000..10_000_000).contains(&burned), "{burned}");
    let ran = hook.run_count;
    assert!(FULL_RUNS.contains(&ran), "{ran} runs for 40 texts");
    assert_eq!(hook.failure_count, 0, "{:?}", hook.last_error);
}

/// What a webhook hears for forty texts of which only the last holds the word.
async fn long_message_with_the_word_at_its_end(w: &World, channel: ChannelId) -> (u16, String) {
    let path = webhook(w, channel).await;
    let body = json!({ "embeds": [forty_texts(BANNED)] });
    let (status, answer) = w.call_json("POST", &path, body).await;
    assert!(w.list_messages_json(channel).await.is_empty(), "{answer}");
    (
        status,
        answer["error"].as_str().unwrap_or_default().to_owned(),
    )
}

#[tokio::test(flavor = "multi_thread")]
async fn a_blocker_reads_the_end_of_a_message_longer_than_its_budget() {
    let w = world("slimm-budget-end").await;
    let channel = general(&w).await;
    let reject = json!({ "action": "reject", "reason": "that word" });
    let allow = json!({ "action": "allow" });
    w.install_hook_module(HookModule {
        id: "blocker",
        wasm: when_sent_after(NEARLY_ALL_FUEL, BANNED, &reject, &allow),
        hooks: vec![interceptor(SEND, "reject", &["content"])],
    })
    .await;
    let (status, said) = long_message_with_the_word_at_its_end(&w, channel).await;
    assert_eq!(status, 403, "{said}");
    assert!(said.contains("that word"), "{said}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_module_is_told_when_it_reads_several_texts_as_one() {
    let w = world("slimm-budget-joined").await;
    let channel = general(&w).await;
    let told = json!({ "action": "reject", "reason": "several texts" });
    let allow = json!({ "action": "allow" });
    w.install_hook_module(HookModule {
        id: "reader",
        wasm: when_sent_after(NEARLY_ALL_FUEL, "joined", &told, &allow),
        hooks: vec![interceptor(SEND, "reject", &["content"])],
    })
    .await;
    deliver(&w, channel, json!({ "content": "one text" })).await;
    let path = webhook(&w, channel).await;
    let long = json!({ "embeds": [forty_texts("fine")] });
    let (status, answer) = w.call_json("POST", &path, long).await;
    assert_eq!(status, 403, "{answer}");
    assert!(answer.to_string().contains("several texts"), "{answer}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_masker_that_cannot_put_its_mask_back_has_the_message_refused() {
    let w = world("slimm-budget-mask").await;
    let channel = general(&w).await;
    install_masker(&w, NEARLY_ALL_FUEL).await;
    let (status, said) = long_message_with_the_word_at_its_end(&w, channel).await;
    assert_eq!(status, 400, "{said}");
    assert!(said.contains("too much text to check"), "{said}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_message_too_long_to_read_at_once_is_refused_and_the_module_not_blamed() {
    let w = world("slimm-budget-long").await;
    let channel = general(&w).await;
    let allow = json!({ "action": "allow" });
    w.install_hook_module(HookModule {
        id: "slow-reader",
        wasm: when_sent_per_byte(12, BANNED, &allow, &allow),
        hooks: vec![interceptor(SEND, "reject", &["content"])],
    })
    .await;
    let path = webhook(&w, channel).await;
    let of = |fields: usize| {
        let long = |n: usize| {
            let (a, b) = ("a".repeat(130), "b".repeat(130));
            json!({ "name": format!("{n} {a}"), "value": format!("{n} {b}") })
        };
        json!({ "embeds": [{ "fields": (0..fields).map(long).collect::<Vec<_>>() }] })
    };
    let (status, body) = w.call_json("POST", &path, of(5)).await;
    assert_eq!(status, 200, "each text fits a run of its own: {body}");
    for _ in 0..6 {
        let (status, body) = w.call_json("POST", &path, of(20)).await;
        assert_eq!(status, 400, "{body}");
        assert!(
            body.to_string().contains("too much text to check"),
            "{body}"
        );
    }
    let module = w.store.installed_module("slow-reader").await.unwrap();
    assert!(module.unwrap().enabled, "the sender chose the length");
    let health = w.store.module_health().await.unwrap();
    let streak = health
        .get("slow-reader")
        .map_or(0, |h| h.consecutive_failures);
    assert_eq!(streak, 0);
}

/// Statements that write how hook runs went, counted on every thread.
struct CountRunWrites(Arc<AtomicUsize>);

struct WritesRuns(bool);

impl Visit for WritesRuns {
    fn record_debug(&mut self, _: &Field, value: &dyn std::fmt::Debug) {
        let text = format!("{value:?}");
        self.0 |= text.contains("INSERT INTO module_run_stats") || text.contains("module_health");
    }
}

impl<S: Subscriber> Layer<S> for CountRunWrites {
    fn on_event(&self, event: &tracing::Event<'_>, _ctx: Context<'_, S>) {
        if event.metadata().target() == "sqlx::query" {
            let mut seen = WritesRuns(false);
            event.record(&mut seen);
            self.0.fetch_add(usize::from(seen.0), Ordering::Relaxed);
        }
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn how_a_long_message_went_is_written_down_in_a_few_statements() {
    let writes = Arc::new(AtomicUsize::new(0));
    tracing::subscriber::set_global_default(
        Registry::default().with(CountRunWrites(Arc::clone(&writes))),
    )
    .expect("a global subscriber needs nextest's one process per test");
    let w = world("slimm-budget-writes").await;
    let channel = general(&w).await;
    w.install_hook_module(HookModule {
        id: "filter",
        wasm: answering(&json!({ "action": "allow" })),
        hooks: vec![interceptor(SEND, "reject", &["content"])],
    })
    .await;
    let path = webhook(&w, channel).await;
    let embeds = json!({ "embeds": [forty_texts("fine")] });
    let before = writes.load(Ordering::Relaxed);
    let (status, body) = w.answer_to("", ("POST", &path), embeds).await;
    assert_eq!(status, 200, "{body}");
    w.state.dock.hooks().settle(&w.state).await;
    let runs = w.runs_of("filter", "@intercept").await;
    assert!(runs >= 40, "{runs}");
    let wrote = writes.load(Ordering::Relaxed) - before;
    assert!(
        (1..=6).contains(&wrote),
        "{wrote} statements for {runs} runs"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn a_webhooks_name_and_every_embed_title_are_checked_before_the_long_rest() {
    let w = world("slimm-budget-order").await;
    let channel = general(&w).await;
    install_masker(&w, NEARLY_ALL_FUEL).await;
    let body = json!({
        "username": BANNED,
        "embeds": [forty_texts("fine"), { "title": BANNED }],
    });
    let stored = deliver(&w, channel, body).await;
    assert_eq!(stored["webhook_username"], "masked");
    assert_eq!(stored["embeds"][1]["title"], "masked");
}

#[tokio::test(flavor = "multi_thread")]
async fn an_expensive_module_does_not_use_up_the_budget_of_the_filter_behind_it() {
    let w = world("slimm-budget-own").await;
    let channel = general(&w).await;
    let allow = json!({ "action": "allow" });
    w.install_hook_module(HookModule {
        id: "expensive",
        wasm: when_sent_after(NEARLY_ALL_FUEL, BANNED, &allow, &allow),
        hooks: vec![interceptor(SEND, "reject", &["content"])],
    })
    .await;
    w.install_hook_module(HookModule {
        id: "masker",
        wasm: when_sent(BANNED, &json!({ "content": "masked" }), &json!({})),
        hooks: vec![interceptor(SEND, "rewrite", &["content"])],
    })
    .await;
    let stored = deliver(&w, channel, json!({ "embeds": [forty_texts(BANNED)] })).await;
    assert_eq!(stored["embeds"][0]["fields"][19]["value"], "masked");
}
