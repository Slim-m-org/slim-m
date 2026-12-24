// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A reaction, an upload and a voice join look at the member's rights again after their permission
//! hook, which can hold them for seconds (decision 0100).

use std::time::Duration;

use serde_json::{Value, json};
use slimm_server::ids::ChannelId;
use slimm_server::permissions::Permissions;
use slimm_server::voice::VoiceService;
use sqlx::Connection;

use crate::support;
use support::fake_sfu::{RecordingRoomService, spawn_sfu};
use support::livekit_webhook::webhook_request;
use support::module_hooks_world::{
    HookModule, answering, hold_threads, permission_hook, starvable_runtime,
};
use support::module_world::{World, world_with};

/// Threads the runtime has; a hook's run needs one.
const THREADS: usize = 2;
const SFU_KEY: &str = "APItestkey";
const SFU_SECRET: &str = "a-test-secret-of-at-least-32-characters";
const IN_2100: i64 = 4_102_444_800_000;

struct Places {
    react: String,
    talk: ChannelId,
    upload_to: ChannelId,
}

/// `nia` may react, attach and connect, and a module that allows all of it stands in front.
async fn hooked(name: &str) -> (World, Places) {
    hooked_with(name, "wss://livekit.example.com").await
}

async fn hooked_with(name: &str, sfu: &str) -> (World, Places) {
    let voice = VoiceService::for_test(sfu, SFU_KEY, SFU_SECRET);
    let w = world_with(name, |builder| builder.voice(voice)).await;
    let rights = [
        Permissions::ADD_REACTIONS,
        Permissions::ATTACH_FILES,
        Permissions::CONNECT,
    ]
    .into_iter()
    .fold(Permissions::NONE, Permissions::union);
    let role = w.store.create_role("doer", rights, false).await.unwrap();
    w.store.assign_role(w.user.id, role).await.unwrap();
    let text = w.store.create_channel("general", "text").await.unwrap().id;
    let talk = w.store.create_channel("lounge", "voice").await.unwrap().id;
    let (status, message) = w.say(text, "react to this").await;
    assert_eq!(status, 200, "{message}");
    w.install_hook_module(HookModule {
        id: "gate",
        wasm: answering(&json!({ "allow": true })),
        hooks: ["reaction.add", "attachment.upload", "voice.join"]
            .map(permission_hook)
            .to_vec(),
    })
    .await;
    let places = Places {
        react: format!("/messages/{}/reactions", message["id"].as_str().unwrap()),
        talk,
        upload_to: text,
    };
    (w, places)
}

/// Makes the request while its hook waits for a thread, and times `nia` out meanwhile.
async fn timed_out_meanwhile(w: &World, method: &str, uri: &str, body: Value) -> (u16, Value) {
    let boss = w.store.create_user("boss", "Boss").await.unwrap().id;
    let threads = hold_threads(THREADS).await;
    let change = async {
        tokio::time::sleep(Duration::from_millis(250)).await;
        w.store
            .set_member_timeout(w.user.id, IN_2100, None, boss)
            .await
            .unwrap();
        drop(threads);
    };
    tokio::join!(w.answer_to(&w.token, (method, uri), body), change).0
}

async fn rows(w: &World, sql: &'static str) -> i64 {
    let url = format!("sqlite://{}", w.db_path);
    let mut conn = sqlx::SqliteConnection::connect(&url).await.unwrap();
    sqlx::query_scalar(sql).fetch_one(&mut conn).await.unwrap()
}

#[test]
fn a_reaction_is_not_stored_for_somebody_timed_out_while_the_hook_ran() {
    starvable_runtime(THREADS).block_on(async {
        let (w, places) = hooked("slimm-rights-reaction").await;
        let uri = format!("{}/%F0%9F%91%8D", places.react);
        let (status, body) = timed_out_meanwhile(&w, "PUT", &uri, json!({})).await;
        assert_eq!(status, 403, "{body}");
        assert_eq!(rows(&w, "SELECT COUNT(*) FROM reactions").await, 0);
    });
}

#[test]
fn a_file_is_not_stored_for_somebody_timed_out_while_the_hook_ran() {
    starvable_runtime(THREADS).block_on(async {
        let (w, places) = hooked("slimm-rights-upload").await;
        let uri = format!("/attachments?channel_id={}", places.upload_to);
        let (status, body) = timed_out_meanwhile(&w, "POST", &uri, json!({ "a": 1 })).await;
        assert_eq!(status, 403, "{body}");
        assert_eq!(rows(&w, "SELECT COUNT(*) FROM attachments").await, 0);
    });
}

#[test]
fn no_upload_session_is_opened_for_somebody_timed_out_while_the_hook_ran() {
    starvable_runtime(THREADS).block_on(async {
        let (w, places) = hooked("slimm-rights-session").await;
        let body = json!({ "size": 3, "channel_id": places.upload_to.to_string() });
        let (status, body) = timed_out_meanwhile(&w, "POST", "/attachments/uploads", body).await;
        assert_eq!(status, 403, "{body}");
        let user = w.user.id.to_string();
        let uploads = w.state.media.uploads();
        assert_eq!(uploads.open_sessions_for(user, 0).await.unwrap(), 0);
    });
}

#[test]
fn a_voice_token_is_not_minted_for_somebody_timed_out_while_the_hook_ran() {
    starvable_runtime(THREADS).block_on(async {
        let (w, places) = hooked("slimm-rights-token").await;
        let uri = format!("/channels/{}/voice/token", places.talk);
        let (status, body) = timed_out_meanwhile(&w, "POST", &uri, json!({})).await;
        assert_eq!(status, 403, "{body}");
        assert!(body.get("token").is_none(), "{body}");
    });
}

#[test]
fn a_first_heartbeat_is_not_recorded_for_somebody_timed_out_while_the_hook_ran() {
    starvable_runtime(THREADS).block_on(async {
        let room = RecordingRoomService::default();
        let sfu = spawn_sfu(room.clone()).await;
        let (w, places) = hooked_with("slimm-rights-heartbeat", &sfu).await;
        let uri = format!("/channels/{}/voice/heartbeat", places.talk);
        let (status, body) = timed_out_meanwhile(&w, "POST", &uri, json!({})).await;
        assert_eq!(status, 403, "{body}");
        assert!(!w.state.voice.has_heartbeat(w.user.id, places.talk));
        let removed = room.removed.lock().unwrap();
        assert!(!removed.is_empty(), "they are still in the room");
    });
}

#[tokio::test(flavor = "multi_thread")]
async fn each_of_them_goes_through_when_nothing_changes_meanwhile() {
    let (w, places) = hooked("slimm-rights-unchanged").await;
    let react = format!("{}/%F0%9F%91%8D", places.react);
    let upload = format!("/attachments?channel_id={}", places.upload_to);
    let token = format!("/channels/{}/voice/token", places.talk);
    let beat = format!("/channels/{}/voice/heartbeat", places.talk);
    for (method, uri, expected) in [
        ("PUT", react, 204),
        ("POST", upload, 201),
        ("POST", token, 200),
        ("POST", beat, 204),
    ] {
        let (status, body) = w.call_json(method, &uri, json!({})).await;
        assert_eq!(status, expected, "{uri}: {body}");
    }
}

/// Makes the request while its hook waits for a thread, and breaks the role reads meanwhile.
async fn reads_break_meanwhile(w: &World, uri: &str, body: Value) -> u16 {
    let threads = hold_threads(THREADS).await;
    let change = async {
        tokio::time::sleep(Duration::from_millis(250)).await;
        let url = format!("sqlite://{}", w.db_path);
        let mut conn = sqlx::SqliteConnection::connect(&url).await.unwrap();
        let sql = "ALTER TABLE member_roles RENAME TO member_roles_gone";
        sqlx::query(sql).execute(&mut conn).await.unwrap();
        drop(threads);
    };
    let answer = tokio::join!(w.answer_to(&w.token, ("POST", uri), body), change);
    answer.0.0
}

#[test]
fn a_read_that_fails_after_the_hook_puts_nobody_out_of_the_room() {
    starvable_runtime(THREADS).block_on(async {
        let room = RecordingRoomService::default();
        let sfu = spawn_sfu(room.clone()).await;
        let (w, places) = hooked_with("slimm-rights-read-beat", &sfu).await;
        let uri = format!("/channels/{}/voice/heartbeat", places.talk);

        let status = reads_break_meanwhile(&w, &uri, json!({})).await;

        assert_eq!(status, 500);
        assert!(room.removed.lock().unwrap().is_empty());
    });
}

#[test]
fn a_read_that_fails_after_the_hook_keeps_a_renewed_join() {
    starvable_runtime(THREADS).block_on(async {
        let room = RecordingRoomService::default();
        let sfu = spawn_sfu(room.clone()).await;
        let (w, places) = hooked_with("slimm-rights-read-join", &sfu).await;
        let report = json!({
            "event": "participant_joined",
            "room": { "name": format!("channel-{}", places.talk) },
            "participant": { "identity": w.user.id.to_string(), "sid": "PA_join" },
        });
        let request = webhook_request(report, SFU_KEY, SFU_SECRET);

        let threads = hold_threads(THREADS).await;
        let answer = tower::ServiceExt::oneshot(w.router.clone(), request);
        let change = async {
            tokio::time::sleep(Duration::from_millis(250)).await;
            let url = format!("sqlite://{}", w.db_path);
            let mut conn = sqlx::SqliteConnection::connect(&url).await.unwrap();
            let sql = "ALTER TABLE member_roles RENAME TO member_roles_gone";
            sqlx::query(sql).execute(&mut conn).await.unwrap();
            drop(threads);
        };
        let (answer, ()) = tokio::join!(answer, change);
        assert_eq!(answer.unwrap().status(), 204);
        tokio::time::sleep(Duration::from_millis(500)).await;

        assert!(room.removed.lock().unwrap().is_empty());
    });
}

#[test]
fn a_voice_token_is_not_minted_for_a_room_locked_while_the_hook_ran() {
    starvable_runtime(THREADS).block_on(async {
        let sfu = spawn_sfu(RecordingRoomService::default()).await;
        let (w, places) = hooked_with("slimm-rights-token-locked", &sfu).await;
        let uri = format!("/channels/{}/voice/token", places.talk);
        w.store.create_user("boss", "Boss").await.unwrap();
        let threads = hold_threads(THREADS).await;
        let change = async {
            tokio::time::sleep(Duration::from_millis(250)).await;
            let url = format!("sqlite://{}", w.db_path);
            let mut conn = sqlx::SqliteConnection::connect(&url).await.unwrap();
            let sql = "UPDATE channels SET room_locked = 1, room_owner_id =
                 (SELECT id FROM users WHERE username = 'boss') WHERE kind = 'voice'";
            sqlx::query(sql).execute(&mut conn).await.unwrap();
            drop(threads);
        };
        let answer = tokio::join!(w.answer_to(&w.token, ("POST", &uri), json!({})), change);
        let (status, body) = answer.0;
        assert_eq!(status, 409, "{body}");
    });
}
