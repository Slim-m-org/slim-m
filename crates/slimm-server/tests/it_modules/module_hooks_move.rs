// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A module that refuses a join also stops a moderator's move and the AFK move, before the person
//! is taken out of the call they are in.

use std::time::{Duration, Instant};

use serde_json::json;
use slimm_server::ids::ChannelId;
use slimm_server::permissions::Permissions;
use slimm_server::store::{AfkAction, AfkSettings};
use slimm_server::voice::{VoiceService, room_for_channel};

use crate::support;
use support::fake_sfu::{RecordingRoomService, spawn_sfu};
use support::module_hooks_world::{HookModule, answering, permission_hook};
use support::module_world::{World, world_with};

struct Calls {
    w: World,
    voice: VoiceService,
    recorder: RecordingRoomService,
    lounge: ChannelId,
    talk: ChannelId,
}

async fn calls(name: &str) -> Calls {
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
        wasm: answering(&json!({ "allow": false, "reason": "not today" })),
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
