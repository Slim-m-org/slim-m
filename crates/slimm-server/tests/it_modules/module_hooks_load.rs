// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A hook's budget counts the module's own work (decision 0100): a busy machine
//! does not let text past a filter, and a module that never stops is still cut off.

use std::time::{Duration, Instant};

use serde_json::json;
use slimm_server::admin_alerts::{Monitor, MonitorSettings};
use slimm_server::ids::{ChannelId, MessageId};

use super::module_hooks_write_paths::webhook;
use crate::support;
use support::module_hooks_world::{
    HookModule, answering, hold_threads, interceptor, permission_hook, starvable_runtime, when_sent,
};
use support::module_world::{World, world};
use support::wasm_fixtures::quick_fuel_burner_wasm;

const SEND: &str = "message.pre_send";
const BANNED: &str = "badword";
async fn general(w: &World) -> ChannelId {
    w.store.create_channel("general", "text").await.unwrap().id
}

/// A second member and their token.
async fn member(w: &World, name: &str) -> String {
    let user = w.store.create_user(name, name).await.unwrap();
    let session = w.store.open_session(user.id, "phone").await.unwrap();
    session.access_token
}

fn message(content: &str) -> serde_json::Value {
    json!({ "id": MessageId::generate().to_string(), "content": content })
}

async fn open_alerts(w: &World) -> Vec<String> {
    let alerts = w.store.list_admin_alerts(0).await.unwrap();
    let open = alerts.into_iter().filter(|a| a.resolved_at.is_none());
    open.map(|a| format!("{}:{}", a.kind, a.subject)).collect()
}

#[test]
fn a_filter_masks_every_text_though_no_thread_is_free_for_a_while() {
    starvable_runtime(2).block_on(async {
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
        let held = hold_threads(2).await;
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(600)).await;
            drop(held);
        });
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
    w.install_hook_module(HookModule {
        id: "looper",
        wasm: quick_fuel_burner_wasm(),
        hooks: vec![interceptor(SEND, "rewrite", &["content"])],
    })
    .await;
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

/// Takes the database's one write lock until the sender drops, or for 4 s.
async fn hold_the_write_lock(w: &World) -> tokio::sync::oneshot::Sender<()> {
    use sqlx::Connection;
    let url = format!("sqlite://{}", w.db_path);
    let mut holder = sqlx::SqliteConnection::connect(&url).await.unwrap();
    sqlx::query("BEGIN IMMEDIATE")
        .execute(&mut holder)
        .await
        .unwrap();
    let (release, released) = tokio::sync::oneshot::channel::<()>();
    tokio::spawn(async move {
        let _ = tokio::time::timeout(Duration::from_secs(4), released).await;
        sqlx::query("ROLLBACK").execute(&mut holder).await.unwrap();
    });
    release
}

#[tokio::test(flavor = "multi_thread")]
async fn a_filter_blocks_though_another_writer_holds_the_database() {
    let w = world("slimm-load-writer").await;
    let channel = general(&w).await;
    let reject = json!({ "action": "reject", "reason": "that word" });
    w.install_hook_module(HookModule {
        id: "blocker",
        wasm: when_sent(BANNED, &reject, &json!({ "action": "allow" })),
        hooks: vec![interceptor(SEND, "reject", &["content"])],
    })
    .await;
    assert_eq!(w.say(channel, "hello").await.0, 200);

    let writer = hold_the_write_lock(&w).await;
    let uri = format!("/channels/{channel}/messages");
    let (status, body) = w.answer_to(&w.token, ("POST", &uri), message(BANNED)).await;
    drop(writer);

    assert_eq!(
        status, 403,
        "the verdict was there before the write: {body}"
    );
    w.state.dock.hooks().settle(&w.state).await;
    let runs = w.runs_of("blocker", "@intercept").await;
    assert_eq!(runs, 2, "the run is still written down");
}

#[test]
fn a_whole_send_shares_one_outer_limit() {
    starvable_runtime(1).block_on(async {
        let w = world("slimm-load-outer").await;
        let channel = general(&w).await;
        let allow = answering(&json!({ "allow": true, "action": "allow" }));
        for id in ["a", "b", "c", "d", "e"] {
            let hook = match id {
                "a" | "b" | "c" => permission_hook("message.send"),
                _ => interceptor(SEND, "reject", &["content"]),
            };
            let (wasm, hooks) = (allow.clone(), vec![hook]);
            w.install_hook_module(HookModule { id, wasm, hooks }).await;
        }
        assert_eq!(w.say(channel, "hello").await.0, 200);

        let held = hold_threads(1).await;
        let started = Instant::now();
        let (status, body) = w.say(channel, "to a busy machine").await;
        let took = started.elapsed();
        drop(held);

        assert_eq!(status, 200, "{body}");
        // Five runs allow 4 s together; a limit for the permission check of its own would add 3.
        assert!(took < Duration::from_millis(5_500), "{took:?}");
    });
}

#[test]
fn checks_stopped_by_the_clock_again_and_again_tell_the_admin_and_stay_on() {
    starvable_runtime(1).block_on(async {
        let w = world("slimm-load-stalled").await;
        let channel = general(&w).await;
        w.install_hook_module(HookModule {
            id: "filter",
            wasm: answering(&json!({ "action": "allow" })),
            hooks: vec![interceptor(SEND, "reject", &["content"])],
        })
        .await;
        let other = member(&w, "ola").await;
        let uri = format!("/channels/{channel}/messages");
        assert_eq!(w.say(channel, "hello").await.0, 200);

        let held = hold_threads(1).await;
        let to = ("POST", uri.as_str());
        let sends = [&w.token, &w.token, &other, &other];
        let sends = sends.map(|token| w.call_json_as(token, to, message("hi")));
        futures_util::future::join_all(sends).await;
        assert!(
            open_alerts(&w).await.is_empty(),
            "four in a row are not enough"
        );
        w.say(channel, "the fifth").await;
        drop(held);

        assert_eq!(open_alerts(&w).await, ["module_stalled:filter"]);
        let module = w.store.installed_module("filter").await.unwrap().unwrap();
        assert!(module.enabled);

        let (path, _guard) = support::TestDirGuard::new("slimm-load-stalled-status");
        std::fs::create_dir_all(&path).unwrap();
        let settings = MonitorSettings {
            data_dir: std::env::temp_dir(),
            backup_status_dir: Some(path.to_string_lossy().into_owned()),
            min_disk_free_mb: 0,
        };
        let mut monitor = Monitor::new(&w.state, settings);
        monitor.tick(0, Duration::from_secs(60)).await;
        assert_eq!(open_alerts(&w).await, ["module_stalled:filter"]);
        assert_eq!(w.say(channel, "all is well").await.0, 200);
        monitor.tick(1, Duration::from_secs(60)).await;
        assert!(open_alerts(&w).await.is_empty(), "a finished run closes it");
    });
}
