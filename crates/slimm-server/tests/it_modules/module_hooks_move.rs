// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A module that refuses a join also stops a moderator's move and the AFK move, before the person
//! is taken out of the call they are in.

use std::time::{Duration, Instant};

use serde_json::{Value, json};
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::{AfkAction, AfkSettings};
use slimm_server::voice::{VoiceService, room_for_channel};

use crate::support;
use support::fake_sfu::{RecordingRoomService, spawn_sfu};
use support::module_hooks_world::{
    HookModule, answering, hold_threads, permission_hook, starvable_runtime,
};
use support::module_world::{World, world_with};

/// Threads the runtime has; a hook's run needs one.
const THREADS: usize = 2;

struct Calls {
    w: World,
    voice: VoiceService,
    recorder: RecordingRoomService,
    lounge: ChannelId,
    talk: ChannelId,
}

async fn calls(name: &str) -> Calls {
    calls_with(name, json!({ "allow": false, "reason": "not today" })).await
}

/// `nia` may move members and sits in the lounge, with a module answering `verdict` to joins.
async fn calls_with(name: &str, verdict: Value) -> Calls {
    let recorder = RecordingRoomService::default();
    let url = spawn_sfu(recorder.clone()).await;
    let voice = VoiceService::for_test(&url, "key", "a-secret-at-least-32-chars-long!");
    let given = voice.clone();
    let w = world_with(name, move |builder| builder.voice(given)).await;
    let rights = Permissions::CONNECT.union(Permissions::MOVE_MEMBERS);
    let role = w.store.create_role("movers", rights, false).await.unwrap();
    w.store.assign_role(w.user.id, role).await.unwrap();
    let lounge = w.store.create_channel("lounge", "voice").await.unwrap().id;
    let talk = w.store.create_channel("talk", "voice").await.unwrap().id;
    recorder.seat_in(&room_for_channel(lounge), &[w.user.id]);
    recorder.seat_in(&room_for_channel(talk), &[]);
    w.install_hook_module(HookModule {
        id: "gate",
        wasm: answering(&verdict),
        hooks: vec![permission_hook("voice.join")],
    })
    .await;
    Calls {
        w,
        voice,
        recorder,
        lounge,
        talk,
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn nobody_is_moved_into_a_call_a_module_refuses() {
    let c = calls("slimm-hooks-move").await;
    let uri = format!(
        "/channels/{}/voice/participants/{}/move",
        c.lounge, c.w.user.id
    );
    let to = json!({ "to_channel_id": c.talk.to_string() });

    let (status, body) = c.w.call_json("POST", &uri, to).await;

    assert_eq!(status, 409, "{body}");
    assert!(
        body["error"].as_str().unwrap().contains("not today"),
        "{body}"
    );
    assert!(c.recorder.removed.lock().unwrap().is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn the_afk_move_leaves_somebody_a_module_refuses_where_they_are() {
    let c = calls("slimm-hooks-afk").await;
    let settings = AfkSettings {
        timeout_minutes: 1,
        action: AfkAction::Move,
        channel_id: Some(c.talk),
    };
    c.w.store.set_afk_settings(settings).await.unwrap();
    let start = Instant::now();
    c.voice
        .record_heartbeat_at_for_test(c.w.user.id, c.lounge, start);
    c.voice.afk().report_at(c.w.user.id, c.lounge, false, start);

    slimm_server::afk_pass_for(&c.w.state, start + Duration::from_secs(120)).await;

    assert!(c.recorder.removed.lock().unwrap().is_empty());
}

/// A second person in the lounge, for `nia` to move.
async fn guest(c: &Calls) -> UserId {
    let guest = c.w.store.create_user("gil", "Gil").await.unwrap().id;
    let role =
        c.w.store
            .create_role("talkers", Permissions::CONNECT, false);
    let role = role.await.unwrap();
    c.w.store.assign_role(guest, role).await.unwrap();
    c.recorder
        .seat_in(&room_for_channel(c.lounge), &[c.w.user.id, guest]);
    guest
}

/// Runs `request` while its hook waits for a thread, and `change` meanwhile.
async fn meanwhile<T>(request: impl Future<Output = T>, change: impl Future<Output = ()>) -> T {
    let threads = hold_threads(THREADS).await;
    let change = async {
        tokio::time::sleep(Duration::from_millis(250)).await;
        change.await;
        drop(threads);
    };
    tokio::join!(request, change).0
}

async fn move_to_talk(c: &Calls, who: UserId) -> (u16, Value) {
    let uri = format!("/channels/{}/voice/participants/{who}/move", c.lounge);
    let to = json!({ "to_channel_id": c.talk.to_string() });
    c.w.call_json("POST", &uri, to).await
}

#[test]
fn somebody_who_left_while_the_hook_ran_is_not_moved() {
    starvable_runtime(THREADS).block_on(async {
        let c = calls_with("slimm-hooks-left", json!({ "allow": true })).await;
        let gil = guest(&c).await;
        let left = async {
            c.recorder
                .seat_in(&room_for_channel(c.lounge), &[c.w.user.id]);
        };

        let (status, body) = meanwhile(move_to_talk(&c, gil), left).await;

        assert_eq!(status, 409, "{body}");
        assert!(c.recorder.removed.lock().unwrap().is_empty());
    });
}

#[test]
fn somebody_who_lost_the_right_to_join_while_the_hook_ran_is_not_moved() {
    starvable_runtime(THREADS).block_on(async {
        let c = calls_with("slimm-hooks-stripped", json!({ "allow": true })).await;
        let gil = guest(&c).await;
        let roles = c.w.store.list_roles().await.unwrap();
        let talkers = roles.into_iter().find(|r| r.name == "talkers").unwrap().id;
        let stripped = async {
            assert!(c.w.store.unassign_role(gil, talkers).await.unwrap());
        };

        let (status, body) = meanwhile(move_to_talk(&c, gil), stripped).await;

        assert_eq!(status, 409, "{body}");
        assert!(c.recorder.removed.lock().unwrap().is_empty());
    });
}

#[test]
fn somebody_who_left_while_the_hook_ran_is_not_moved_to_the_afk_channel() {
    starvable_runtime(THREADS).block_on(async {
        let c = calls_with("slimm-hooks-afk-left", json!({ "allow": true })).await;
        let settings = AfkSettings {
            timeout_minutes: 1,
            action: AfkAction::Move,
            channel_id: Some(c.talk),
        };
        c.w.store.set_afk_settings(settings).await.unwrap();
        let start = Instant::now();
        c.voice
            .record_heartbeat_at_for_test(c.w.user.id, c.lounge, start);
        c.voice.afk().report_at(c.w.user.id, c.lounge, false, start);
        let left = async { c.recorder.seat_in(&room_for_channel(c.lounge), &[]) };

        let pass = slimm_server::afk_pass_for(&c.w.state, start + Duration::from_secs(120));
        meanwhile(pass, left).await;

        assert!(c.recorder.removed.lock().unwrap().is_empty());
    });
}
