// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A hook's budget counts the module's own work (decision 0100): a busy machine
//! does not let text past a filter, and a module that never stops is still cut off.

use std::time::Duration;

use serde_json::json;
use slimm_server::ids::ChannelId;

use crate::support;
use support::module_hooks_world::{HookModule, interceptor, when_sent};
use support::module_world::{World, world};
use support::wasm_fixtures::quick_fuel_burner_wasm;

const SEND: &str = "message.pre_send";
const BANNED: &str = "badword";
/// Full-length hook runs one message may pay for; each leaves a little fuel, which starts one more.
const FULL_RUNS: std::ops::RangeInclusive<i64> = 20..=21;

async fn general(w: &World) -> ChannelId {
    w.store.create_channel("general", "text").await.unwrap().id
}

async fn webhook(w: &World, channel: ChannelId) -> String {
    let minted = w
        .store
        .create_webhook(channel, "alerts", w.user.id)
        .await
        .unwrap();
    format!("/webhooks/{}/{}?wait=true", minted.webhook.id, minted.token)
}

async fn install_looper(w: &World) {
    w.install_hook_module(HookModule {
        id: "looper",
        wasm: quick_fuel_burner_wasm(),
        hooks: vec![interceptor(SEND, "rewrite", &["content"])],
    })
    .await;
}

#[test]
fn a_filter_masks_every_text_though_no_thread_is_free_for_a_while() {
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .max_blocking_threads(2)
        .build()
        .unwrap();
    runtime.block_on(async {
        let w = world("slimm-load-mask").await;
        let channel = general(&w).await;
        let other = w.store.create_channel("other", "text").await.unwrap().id;
        let path = webhook(&w, channel).await;
        w.install_hook_module(HookModule {
            id: "masker",
            wasm: when_sent(BANNED, &json!({ "content": "masked" }), &json!({})),
            hooks: vec![interceptor(SEND, "rewrite", &["content"])],
        })
        .await;
        // Compiled before the threads go, so what waits for one is the run itself.
        assert_eq!(w.say(other, "hello").await.0, 200);
        for _ in 0..2 {
            tokio::task::spawn_blocking(|| std::thread::sleep(Duration::from_millis(600)));
        }
        let body = json!({
            "content": BANNED,
            "username": BANNED,
            "embeds": [{ "title": format!("a {BANNED}"), "description": BANNED }],
        });
        // More sends than the hook lane has slots, so some wait for a slot and not for a thread.
        let sends = futures_util::future::join_all((0..6).map(|_| w.say(other, BANNED)));
        let ((status, answer), said) = tokio::join!(w.call_json("POST", &path, body), sends);
        assert_eq!(status, 200, "{answer}");
        for (status, answer) in said {
            assert_eq!(status, 200, "{answer}");
            assert_eq!(answer["content"], "masked");
        }
        let stored = w.list_messages_json(channel).await.remove(0);
        assert_eq!(stored["content"], "masked");
        assert_eq!(stored["webhook_username"], "masked");
        assert_eq!(stored["embeds"][0]["title"], "masked");
        assert_eq!(stored["embeds"][0]["description"], "masked");
    });
}

#[tokio::test(flavor = "multi_thread")]
async fn a_module_that_never_stops_runs_out_of_fuel_and_is_switched_off() {
    let w = world("slimm-load-loop").await;
    let channel = general(&w).await;
    install_looper(&w).await;
    for n in 0..5 {
        let (status, body) = w.say(channel, &format!("message {n}")).await;
        assert_eq!(status, 200, "{body}");
    }
    let stats = w.store.module_run_stats().await.unwrap();
    let last = stats["looper"][0].last_error.clone().unwrap_or_default();
    assert!(last.contains("out of fuel"), "{last}");
    let module = w.store.installed_module("looper").await.unwrap().unwrap();
    assert!(!module.enabled, "its own endless loop still counts");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_message_with_many_texts_pays_for_a_capped_number_of_full_runs() {
    let w = world("slimm-load-cap").await;
    let channel = general(&w).await;
    let path = webhook(&w, channel).await;
    install_looper(&w).await;
    let fields: Vec<_> = (0..20)
        .map(|n| json!({ "name": format!("name {n}"), "value": format!("value {n}") }))
        .collect();
    let (status, answer) = w
        .call_json("POST", &path, json!({ "embeds": [{ "fields": fields }] }))
        .await;
    assert_eq!(status, 200, "{answer}");
    let runs = w.runs_of("looper", "@intercept").await;
    assert!(FULL_RUNS.contains(&runs), "{runs} runs for 40 texts");
}
