// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One member's messages cannot switch a failing hook off for everybody; they tell the admins.

use std::time::Duration;

use serde_json::json;
use slimm_server::admin_alerts::{Monitor, MonitorSettings};
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::permissions::Permissions;
use sqlx::Connection;

use crate::support;
use support::module_hooks_world::{HookModule, answering, interceptor, trapping};
use support::module_world::{World, world};

async fn filtered(name: &str) -> (World, ChannelId) {
    let w = world(name).await;
    let channel = w.store.create_channel("general", "text").await.unwrap().id;
    w.install_hook_module(HookModule {
        id: "filter",
        wasm: trapping(),
        hooks: vec![interceptor("message.pre_send", "reject", &["content"])],
    })
    .await;
    (w, channel)
}

async fn enabled(w: &World) -> bool {
    let module = w.store.installed_module("filter").await.unwrap();
    module.unwrap().enabled
}

async fn open_alerts(w: &World) -> Vec<String> {
    let alerts = w.store.list_admin_alerts(0).await.unwrap();
    let open = alerts.into_iter().filter(|a| a.resolved_at.is_none());
    let kinds = open.map(|a| a.kind);
    kinds.filter(|kind| kind.starts_with("module_")).collect()
}

#[tokio::test(flavor = "multi_thread")]
async fn one_members_failures_leave_the_filter_on_and_tell_the_admins() {
    let (w, channel) = filtered("slimm-hooks-one-sender").await;
    for n in 0..12 {
        w.say(channel, &format!("message {n}")).await;
    }

    assert!(enabled(&w).await, "one member switched it off");
    let settings = MonitorSettings {
        data_dir: std::env::temp_dir(),
        backup_status_dir: None,
        min_disk_free_mb: 0,
        managed: false,
    };
    let mut monitor = Monitor::new(&w.state, settings);
    monitor.tick(0, Duration::from_secs(60)).await;
    assert_eq!(open_alerts(&w).await, ["module_failing"]);
    assert_eq!(w.runs_of("filter", "@intercept").await, 12);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_filter_that_fails_for_several_members_is_switched_off() {
    let (w, channel) = filtered("slimm-hooks-many-senders").await;
    w.several_say(channel, 5).await;

    assert!(!enabled(&w).await);
    assert_eq!(open_alerts(&w).await, ["module_breaker"]);
}

async fn members(w: &World, names: &[&str]) -> Vec<(UserId, String)> {
    let mut out = Vec::new();
    for name in names {
        let member = w.store.create_user(name, name).await.unwrap();
        let session = w.store.open_session(member.id, "cli").await.unwrap();
        out.push((member.id, session.access_token));
    }
    out
}

async fn speak(w: &World, channel: ChannelId, token: &str, times: usize) {
    for n in 0..times {
        let body = json!({ "id": MessageId::generate().to_string(), "content": format!("m {n}") });
        let uri = format!("/channels/{channel}/messages");
        let (status, body) = w.call_json_as(token, ("POST", &uri), body).await;
        assert_eq!(status, 200, "{body}");
    }
}

/// Two members use up their shares, `clear` ends the module's count, and three members then fail
/// often enough between them to turn it off.
async fn still_trips_after(name: &str, clear: impl AsyncFnOnce(&World)) {
    let (w, channel) = filtered(name).await;
    let three = members(&w, &["omar", "pia", "quin"]).await;
    speak(&w, channel, &three[0].1, 2).await;
    speak(&w, channel, &three[1].1, 2).await;

    clear(&w).await;
    for _ in 0..2 {
        for (_, token) in &three {
            speak(&w, channel, token, 1).await;
        }
    }

    assert!(!enabled(&w).await, "the shares outlived the count");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_good_background_run_frees_every_senders_share() {
    still_trips_after("slimm-hooks-background-ok", async |w| {
        w.store.record_module_background_ok("filter").await.unwrap();
    })
    .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn turning_a_module_off_and_on_frees_every_senders_share() {
    still_trips_after("slimm-hooks-re-enabled", async |w| {
        w.store.set_module_enabled("filter", false).await.unwrap();
        w.store.set_module_enabled("filter", true).await.unwrap();
    })
    .await;
}

async fn sql(w: &World, statement: &'static str) {
    let url = format!("sqlite://{}", w.db_path);
    let mut conn = sqlx::SqliteConnection::connect(&url).await.unwrap();
    sqlx::query(statement).execute(&mut conn).await.unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn a_failure_that_could_not_be_stored_uses_no_share() {
    let (w, channel) = filtered("slimm-hooks-not-stored").await;
    let three = members(&w, &["omar", "pia", "quin"]).await;
    sql(
        &w,
        "CREATE TRIGGER no_count BEFORE INSERT ON module_health
         BEGIN SELECT RAISE(ABORT, 'no'); END",
    )
    .await;
    for (_, token) in &three {
        speak(&w, channel, token, 2).await;
    }
    sql(&w, "DROP TRIGGER no_count").await;

    for _ in 0..2 {
        for (_, token) in &three {
            speak(&w, channel, token, 1).await;
        }
    }

    assert!(!enabled(&w).await);
}

/// One member's run has raised `module_failing`; `end` happens and the monitor looks again.
async fn alerts_after(name: &str, end: impl AsyncFnOnce(&World, UserId)) -> Vec<String> {
    let (w, channel) = filtered(name).await;
    let one = members(&w, &["omar"]).await;
    speak(&w, channel, &one[0].1, 6).await;
    assert_eq!(open_alerts(&w).await, ["module_failing"]);

    end(&w, one[0].0).await;
    tick(&w).await;
    open_alerts(&w).await
}

async fn tick(w: &World) {
    let settings = MonitorSettings {
        data_dir: std::env::temp_dir(),
        backup_status_dir: None,
        min_disk_free_mb: 0,
        managed: false,
    };
    let mut monitor = Monitor::new(&w.state, settings);
    monitor.tick(0, Duration::from_secs(60)).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn the_failing_alert_closes_once_the_module_is_uninstalled() {
    let open = alerts_after("slimm-hooks-uninstalled", async |w, _| {
        w.store.uninstall_module("filter").await.unwrap();
    })
    .await;
    assert!(open.is_empty(), "{open:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn the_failing_alert_closes_once_the_module_is_replaced() {
    let open = alerts_after("slimm-hooks-replaced", async |w, _| {
        w.install_hook_module(HookModule {
            id: "filter",
            wasm: answering(&json!({ "action": "allow" })),
            hooks: vec![interceptor("message.pre_send", "reject", &["content"])],
        })
        .await;
    })
    .await;
    assert!(open.is_empty(), "{open:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn the_failing_alert_closes_once_the_member_is_removed() {
    let open = alerts_after("slimm-hooks-member-gone", async |w, member| {
        let admin = w
            .store
            .create_role("boss", Permissions::ADMINISTRATOR, false);
        w.store
            .assign_role(w.user.id, admin.await.unwrap())
            .await
            .unwrap();
        w.store
            .remove_from_space(member, w.user.id, None)
            .await
            .unwrap();
    })
    .await;
    assert!(open.is_empty(), "{open:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_members_webhooks_count_as_one_sender_with_them() {
    let (w, channel) = filtered("slimm-hooks-webhooks").await;
    let mut webhooks = Vec::new();
    for name in ["one", "two", "three"] {
        let made = w
            .store
            .create_webhook(channel, name, w.user.id)
            .await
            .unwrap();
        webhooks.push(format!("/webhooks/{}/{}", made.webhook.id, made.token));
    }
    for uri in webhooks.iter().cycle().take(9) {
        let body = json!({ "content": "from a webhook" });
        let (status, body) = w.call_json("POST", uri, body).await;
        assert!(status < 300, "{status} {body}");
    }
    for n in 0..3 {
        w.say(channel, &format!("in person {n}")).await;
    }

    assert!(enabled(&w).await, "one member's webhooks turned it off");
}
