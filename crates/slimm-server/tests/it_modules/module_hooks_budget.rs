// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What one message with many texts may cost (decision 0100): each module has a
//! capped share of its own, the texts that stand out are checked first, and
//! what a cap left unchecked shows in the module's stats.

use serde_json::{Value, json};
use slimm_server::ids::ChannelId;

use super::module_hooks_write_paths::webhook;
use crate::support;
use support::module_hooks_world::{
    HookModule, NEARLY_ALL_FUEL, interceptor, when_sent, when_sent_after,
};
use support::module_world::{World, world};

const SEND: &str = "message.pre_send";
const BANNED: &str = "badword";
/// Full-length runs one module may make on a message; each leaves a little fuel, which starts one more.
const FULL_RUNS: std::ops::RangeInclusive<i64> = 20..=21;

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
async fn a_module_pays_for_a_capped_number_of_full_runs_and_the_rest_shows_in_its_stats() {
    let w = world("slimm-budget-cap").await;
    let channel = general(&w).await;
    install_masker(&w, NEARLY_ALL_FUEL).await;
    deliver(&w, channel, json!({ "embeds": [forty_texts("fine")] })).await;

    let stats = w.store.module_run_stats().await.unwrap();
    let hook = &stats["masker"][0];
    let burned = hook.max_fuel_used;
    assert!((9_500_000..10_000_000).contains(&burned), "{burned}");
    let ran = hook.run_count - hook.failure_count;
    assert!(FULL_RUNS.contains(&ran), "{ran} runs for 40 texts");
    assert_eq!(hook.failure_count, 1, "once a message, not once a text");
    let last = hook.last_error.clone().unwrap_or_default();
    assert!(last.contains("used up its fuel"), "{last}");
    let health = w.store.module_health().await.unwrap();
    let streak = health.get("masker").map_or(0, |h| h.consecutive_failures);
    assert_eq!(streak, 0, "a cap is not a failure of the module");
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
