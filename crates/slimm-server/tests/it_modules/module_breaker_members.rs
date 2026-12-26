// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One member cannot switch a failing module off through its rooms or the events they cause;
//! several members' failures still do.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::http::{run_module_timers, spawn_module_events};
use slimm_server::ids::{ChannelId, MessageId};
use slimm_server::store::{
    DockProvenance, InstallModuleRequest, ModulePlatform, ModuleRuntimeLimits, Store, TimerSpec,
};

use crate::support;
use support::module_events_world::EventModule;
use support::module_hooks_world::{interceptor, trapping};
use support::module_world::{Install, World, world};
use support::room_world::{RoomWorld, marker_fails_raw_wasm, marker_fails_wasm, room_world};
use support::wait::wait_for;
use support::wasm_fixtures::sha256_hex;

async fn enabled(store: &Store, id: &str) -> bool {
    store.installed_module(id).await.unwrap().unwrap().enabled
}

async fn open_alerts(store: &Store) -> Vec<String> {
    let alerts = store.list_admin_alerts(0).await.unwrap();
    let open = alerts.into_iter().filter(|a| a.resolved_at.is_none());
    let kinds = open.map(|a| a.kind);
    kinds.filter(|kind| kind.starts_with("module_")).collect()
}

async fn flaky_room(name: &str) -> RoomWorld {
    let next = json!({ "$slim": "room/1", "state": { "n": 1 } });
    room_world(name, "flaky", marker_fails_wasm("boom", &next)).await
}

#[tokio::test]
async fn one_members_room_inputs_leave_the_module_on_and_tell_the_admins() {
    let r = flaky_room("slimm-breaker-room-one").await;
    let ava = r.player("ava").await;
    r.join_call(&ava);
    // The whole of one member's burst allowance for room inputs.
    for _ in 0..8 {
        assert_eq!(r.input(&ava, "boom").await.0, StatusCode::OK);
    }

    assert!(
        enabled(&r.w.store, "flaky").await,
        "one member switched it off"
    );
    assert_eq!(open_alerts(&r.w.store).await, ["module_failing"]);
}

#[tokio::test]
async fn a_room_module_that_fails_for_several_members_is_switched_off() {
    let r = flaky_room("slimm-breaker-room-many").await;
    let players = [
        r.player("ava").await,
        r.player("ben").await,
        r.player("cy").await,
    ];
    for player in &players {
        r.join_call(player);
    }
    for player in players.iter().cycle().take(5) {
        r.input(player, "boom").await;
    }

    assert!(!enabled(&r.w.store, "flaky").await);
    assert_eq!(open_alerts(&r.w.store).await, ["module_breaker"]);
}

/// A world whose module traps on every event of `kind`, and sessions for `names`.
async fn failing_listener(
    name: &str,
    kind: &str,
    names: &[&str],
) -> (World, ChannelId, Vec<String>) {
    let w = world(name).await;
    let channel = w.store.create_channel("general", "text").await.unwrap().id;
    w.install_event_module(EventModule {
        id: "crashy",
        wasm: trapping(),
        subscribes: &[kind],
        approved: &["events"],
    })
    .await;
    let mut tokens = Vec::new();
    for name in names {
        let member = w.store.create_user(name, name).await.unwrap();
        let session = w.store.open_session(member.id, "cli").await.unwrap();
        tokens.push(session.access_token);
    }
    (w, channel, tokens)
}

async fn speak(w: &World, channel: ChannelId, token: &str) -> MessageId {
    let id = MessageId::generate();
    let body: Value = json!({ "id": id.to_string(), "content": "hello" });
    let uri = format!("/channels/{channel}/messages");
    let (status, body) = w.call_json_as(token, ("POST", &uri), body).await;
    assert_eq!(status, 200, "{body}");
    id
}

/// Waits until `count` event runs have been counted against the module, or it was turned off.
async fn settled(w: &World, count: i64) {
    wait_for("the event runs", || async {
        let off = !enabled(&w.store, "crashy").await;
        let health = w.store.module_health().await.unwrap();
        let ran = w.event_runs("crashy").await;
        let counted = health
            .get("crashy")
            .is_some_and(|h| h.consecutive_failures >= 2);
        (off || (ran >= count && counted)).then_some(())
    })
    .await;
}

#[tokio::test]
async fn one_members_messages_leave_an_event_module_on_and_tell_the_admins() {
    let (w, channel, tokens) =
        failing_listener("slimm-breaker-event-one", "message.created", &["omar"]).await;
    let _consumer = spawn_module_events(w.state.clone());
    for _ in 0..8 {
        speak(&w, channel, &tokens[0]).await;
    }

    settled(&w, 8).await;
    wait_for("the alert or the breaker", || async {
        (!open_alerts(&w.store).await.is_empty()).then_some(())
    })
    .await;
    assert!(
        enabled(&w.store, "crashy").await,
        "one member switched it off"
    );
    assert_eq!(open_alerts(&w.store).await, ["module_failing"]);
}

#[tokio::test]
async fn one_members_deletions_leave_an_event_module_on() {
    let (w, channel, tokens) =
        failing_listener("slimm-breaker-event-delete", "message.deleted", &["omar"]).await;
    let _consumer = spawn_module_events(w.state.clone());
    for _ in 0..8 {
        let id = speak(&w, channel, &tokens[0]).await;
        let uri = format!("/channels/{channel}/messages/{id}");
        let (status, body) = w
            .call_json_as(&tokens[0], ("DELETE", &uri), json!({}))
            .await;
        assert!(status < 300, "{body}");
    }

    settled(&w, 8).await;
    wait_for("the alert or the breaker", || async {
        (!open_alerts(&w.store).await.is_empty()).then_some(())
    })
    .await;
    assert!(
        enabled(&w.store, "crashy").await,
        "one member switched it off"
    );
}

#[tokio::test]
async fn an_event_module_that_fails_for_several_members_is_switched_off() {
    let (w, channel, tokens) = failing_listener(
        "slimm-breaker-event-many",
        "message.created",
        &["omar", "pia", "quin"],
    )
    .await;
    let _consumer = spawn_module_events(w.state.clone());
    for token in tokens.iter().cycle().take(6) {
        speak(&w, channel, token).await;
    }

    wait_for("the breaker", || async {
        (!enabled(&w.store, "crashy").await).then_some(())
    })
    .await;
}

/// A module whose message check fails while its event runs succeed.
async fn install_check_and_listener(w: &World) {
    let next = json!({ "$slim": "room/1", "state": {} });
    let wasm = marker_fails_wasm("@intercept", &next);
    let sha256 = sha256_hex(&wasm);
    let approved = ["interceptors".to_owned(), "events".to_owned()];
    let platform = ModulePlatform {
        addon_api: 3,
        hooks: vec![interceptor("message.pre_send", "reject", &["content"])],
        subscriptions: vec!["message.created".into()],
        ..ModulePlatform::default()
    };
    w.store
        .install_module_from_dock(
            InstallModuleRequest {
                id: "both",
                name: "Both",
                version: "0.1.0",
                artifact_sha256: &sha256,
                approved_capabilities: &approved,
                runtime_limits: &ModuleRuntimeLimits::default(),
                permissions: &[],
                extension_points: &[],
            },
            &wasm,
            &DockProvenance {
                manifest_json: None,
                host_capabilities: &approved,
                source_repo: None,
                network_hosts: &[],
                local_network_approved: false,
                schedules: &[],
                platform: &platform,
                web_page: None,
            },
        )
        .await
        .unwrap();
    w.store.set_module_enabled("both", true).await.unwrap();
    w.store.ensure_module_bot("both", "Both").await.unwrap();
}

#[tokio::test]
async fn a_working_event_run_does_not_end_a_failing_checks_run() {
    let w = world("slimm-breaker-check-and-event").await;
    let channel = w.store.create_channel("general", "text").await.unwrap().id;
    install_check_and_listener(&w).await;
    let _consumer = spawn_module_events(w.state.clone());

    for sent in 1..=6 {
        speak(&w, channel, &w.token).await;
        wait_for("the event run", || async {
            (w.event_runs("both").await >= sent).then_some(())
        })
        .await;
    }

    wait_for("the alert", || async {
        (open_alerts(&w.store).await == ["module_failing"]).then_some(())
    })
    .await;
    assert!(enabled(&w.store, "both").await);
}

/// A module whose command arms a timer whose run fails.
async fn install_timer_that_fails(w: &World) {
    let arms = r#"{"ok":true,"output":"ok","run_after":{"command":"run","input":"boom"}}"#;
    w.install(Install {
        id: "pomo",
        wasm: marker_fails_raw_wasm("boom", arms),
        declared: &["schedule"],
        approved_host: &["schedule"],
    })
    .await;
    w.store.ensure_module_bot("pomo", "Pomo").await.unwrap();
}

const WHEN_DUE: i64 = i64::MAX / 2;

#[tokio::test]
async fn timers_one_member_armed_leave_the_module_on() {
    let w = world("slimm-breaker-timer-one").await;
    install_timer_that_fails(&w).await;
    for _ in 0..8 {
        w.run_in("pomo", None).await;
        assert_eq!(run_module_timers(&w.state, WHEN_DUE).await.unwrap(), 1);
    }

    assert!(
        enabled(&w.store, "pomo").await,
        "one member switched it off"
    );
    assert_eq!(open_alerts(&w.store).await, ["module_failing"]);
}

#[tokio::test]
async fn timers_several_members_armed_still_switch_a_failing_module_off() {
    let w = world("slimm-breaker-timer-many").await;
    install_timer_that_fails(&w).await;
    for name in ["omar", "pia", "quin"].iter().cycle().take(6) {
        let member = match w.store.live_user_id_by_username(name).await.unwrap() {
            Some(known) => known,
            None => w.store.create_user(name, name).await.unwrap().id,
        };
        let timer = TimerSpec {
            command: "run",
            key: "",
            input: "boom",
            channel_id: None,
            run_at: 1,
            armed_by: Some(member),
        };
        w.store.set_module_timer("pomo", &timer, 32).await.unwrap();
        run_module_timers(&w.state, WHEN_DUE).await.unwrap();
    }

    assert!(!enabled(&w.store, "pomo").await);
}

#[tokio::test]
async fn a_timer_set_again_by_its_own_run_stays_the_same_members() {
    let w = world("slimm-breaker-timer-again").await;
    install_timer_that_fails(&w).await;
    w.run_in("pomo", None).await;
    let armed = w.store.due_module_timers(WHEN_DUE, 4).await.unwrap();
    let by = armed[0].armed_by.expect("the member who ran the command");
    let again = TimerSpec {
        command: "run",
        key: "",
        input: "go",
        channel_id: None,
        run_at: 1,
        armed_by: Some(by),
    };
    w.store.set_module_timer("pomo", &again, 32).await.unwrap();

    assert_eq!(run_module_timers(&w.state, WHEN_DUE).await.unwrap(), 1);

    let next = w.store.due_module_timers(WHEN_DUE, 4).await.unwrap();
    assert_eq!(next[0].armed_by, Some(by));
}
