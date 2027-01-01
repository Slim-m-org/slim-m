// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Losing View or Connect ends the call at the SFU straight away, not when the heartbeat goes stale.
//! A LiveKit token cannot be revoked, so the proof is a `RemoveParticipant` reaching a fake room service.

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::http::{self, AppState, evict_who_lost_access, spawn_voice_access_watch};
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::voice::VoiceService;

use crate::support;
use support::app::{Account, call_as, register_account};
use support::fake_sfu::{RecordingRoomService, spawn_sfu};
use support::livekit_webhook::webhook_request;
use support::wait::{wait_until, wait_until_async};

const SFU_KEY: &str = "key";
const SFU_SECRET: &str = "a-secret-at-least-32-chars-long!";

pub(crate) struct Call {
    pub(crate) recorder: RecordingRoomService,
    pub(crate) router: Router,
    pub(crate) state: AppState,
    pub(crate) admin: Account,
    pub(crate) member: Account,
    pub(crate) channel: String,
    pub(crate) pool: sqlx::SqlitePool,
    _db: support::TestDbGuard,
}

impl Call {
    /// An admin and a member, both on a voice channel's call.
    pub(crate) async fn start(watch: bool) -> Self {
        let recorder = RecordingRoomService::default();
        let url = spawn_sfu(recorder.clone()).await;
        let (store, pool, db) = support::new_store_with_pool("slimm-voice-access-revoked").await;
        let admin = register_account(&store, "admin").await;
        let member = register_account(&store, "member").await;
        let voice = VoiceService::for_test(&url, SFU_KEY, SFU_SECRET);
        let state = support::app::builder(store).voice(voice).build();
        if watch {
            spawn_voice_access_watch(state.clone());
        }
        let router = http::router(state.clone());
        let (status, body) = call_as(
            &router,
            "POST",
            "/channels",
            &admin.token,
            Some(json!({ "name": "lounge", "kind": "voice" })),
        )
        .await;
        assert!(status.is_success(), "create channel: {status} {body}");
        let channel = body["id"].as_str().unwrap().to_owned();
        let call = Self {
            recorder,
            router,
            state,
            admin,
            member,
            channel,
            pool,
            _db: db,
        };
        for token in [&call.admin.token, &call.member.token] {
            assert_eq!(call.heartbeat(token).await, StatusCode::NO_CONTENT);
        }
        call
    }

    pub(crate) async fn heartbeat(&self, token: &str) -> StatusCode {
        let uri = format!("/channels/{}/voice/heartbeat", self.channel);
        call_as(&self.router, "POST", &uri, token, None).await.0
    }

    pub(crate) async fn admin(&self, method: &str, uri: &str, body: Option<Value>) {
        let (status, body) = call_as(&self.router, method, uri, &self.admin.token, body).await;
        assert!(status.is_success(), "{method} {uri}: {status} {body}");
    }

    pub(crate) async fn overwrite(
        &self,
        kind: &str,
        id: impl std::fmt::Display,
        allow: Permissions,
        deny: Permissions,
    ) {
        let uri = format!("/channels/{}/overwrites/{kind}/{id}", self.channel);
        let body = json!({ "allow": allow.bits(), "deny": deny.bits() });
        self.admin("PUT", &uri, Some(body)).await;
    }

    /// The SFU reporting that `user` joined the call's room.
    pub(crate) async fn sfu_reports_join(&self, user: UserId) {
        self.sfu_reports_join_as(user, "PA_join").await;
    }

    /// [`Self::sfu_reports_join`] for a connection the SFU numbers `sid`, so a rejoin is a new one.
    pub(crate) async fn sfu_reports_join_as(&self, user: UserId, sid: &str) {
        use tower::ServiceExt;
        let body = json!({
            "event": "participant_joined",
            "room": { "name": format!("channel-{}", self.channel) },
            "participant": { "identity": user.to_string(), "sid": sid },
        });
        let request = webhook_request(body, SFU_KEY, SFU_SECRET);
        let response = self.router.clone().oneshot(request).await.unwrap();
        assert_eq!(response.status(), StatusCode::NO_CONTENT);
    }

    /// The SFU reporting that `user` left the call's room.
    pub(crate) async fn sfu_reports_leave(&self, user: UserId) {
        use tower::ServiceExt;
        let body = json!({
            "event": "participant_left",
            "room": { "name": format!("channel-{}", self.channel) },
            "participant": { "identity": user.to_string(), "sid": "PA_join" },
        });
        let request = webhook_request(body, SFU_KEY, SFU_SECRET);
        let response = self.router.clone().oneshot(request).await.unwrap();
        assert_eq!(response.status(), StatusCode::NO_CONTENT);
    }

    pub(crate) fn removed(&self, user: UserId) -> bool {
        let room = format!("channel-{}", self.channel);
        self.recorder
            .removed
            .lock()
            .unwrap()
            .iter()
            .any(|c| c["room"] == room.as_str() && c["identity"] == user.to_string().as_str())
    }

    pub(crate) fn in_call(&self, user: UserId) -> bool {
        self.state
            .voice
            .has_heartbeat(user, ChannelId(self.channel.parse().unwrap()))
    }
}

#[tokio::test]
async fn a_member_overwrite_denying_connect_ends_their_call_at_once() {
    let call = Call::start(true).await;

    call.overwrite(
        "member",
        call.member.id,
        Permissions::NONE,
        Permissions::CONNECT,
    )
    .await;

    wait_until("the member is removed from the room", || {
        call.removed(call.member.id)
    })
    .await;
    assert!(!call.in_call(call.member.id));
    assert!(
        call.in_call(call.admin.id),
        "the admin kept access and stays"
    );
    assert!(!call.removed(call.admin.id));
}

#[tokio::test]
async fn losing_the_role_that_granted_view_ends_the_call() {
    let call = Call::start(true).await;
    let (status, role) = call_as(
        &call.router,
        "POST",
        "/roles",
        &call.admin.token,
        Some(json!({ "name": "regulars", "permissions": 0 })),
    )
    .await;
    assert!(status.is_success(), "create role: {status} {role}");
    let role = role["id"].as_str().unwrap().to_owned();
    let assignment = format!("/members/{}/roles/{role}", call.member.id);
    call.admin("PUT", &assignment, None).await;
    let (_, roles) = call_as(&call.router, "GET", "/roles", &call.admin.token, None).await;
    let everyone = roles
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["is_everyone"] == true)
        .unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    call.overwrite("role", &role, Permissions::VIEW_CHANNEL, Permissions::NONE)
        .await;
    call.overwrite(
        "role",
        &everyone,
        Permissions::NONE,
        Permissions::VIEW_CHANNEL,
    )
    .await;
    evict_who_lost_access(&call.state).await;
    assert!(
        !call.removed(call.member.id),
        "the role still grants View, so the member stays"
    );

    call.admin("DELETE", &assignment, None).await;

    wait_until("the member is removed once the role is gone", || {
        call.removed(call.member.id)
    })
    .await;
    assert!(!call.removed(call.admin.id));
}

/// The heartbeat that is refused is itself proof the caller is still in the room.
#[tokio::test]
async fn a_refused_heartbeat_ends_the_call_even_without_the_watch() {
    let call = Call::start(false).await;
    call.overwrite(
        "member",
        call.member.id,
        Permissions::NONE,
        Permissions::CONNECT,
    )
    .await;
    assert!(!call.removed(call.member.id));

    assert_eq!(
        call.heartbeat(&call.member.token).await,
        StatusCode::FORBIDDEN
    );

    assert!(call.removed(call.member.id));
    assert!(!call.in_call(call.member.id));
}

/// In the room on a token, but access went before a first heartbeat landed, so no pass lists them.
#[tokio::test]
async fn a_refused_first_heartbeat_ends_the_call_too() {
    let call = Call::start(false).await;
    let channel = ChannelId(call.channel.parse().unwrap());
    call.state
        .voice
        .forget_heartbeat_reporting_removed(call.member.id, channel);
    call.overwrite(
        "member",
        call.member.id,
        Permissions::NONE,
        Permissions::CONNECT,
    )
    .await;

    assert_eq!(
        call.heartbeat(&call.member.token).await,
        StatusCode::FORBIDDEN
    );

    assert!(call.removed(call.member.id));
}

/// The SFU renews every token it accepts, so one minted before the access went still gets in.
#[tokio::test]
async fn a_join_the_sfu_reports_for_someone_without_connect_is_removed() {
    let call = Call::start(false).await;
    let channel = ChannelId(call.channel.parse().unwrap());
    call.state
        .voice
        .forget_heartbeat_reporting_removed(call.member.id, channel);
    call.overwrite(
        "member",
        call.member.id,
        Permissions::NONE,
        Permissions::CONNECT,
    )
    .await;

    call.sfu_reports_join(call.member.id).await;

    wait_until("the member is removed from the room", || {
        call.removed(call.member.id)
    })
    .await;
}

#[tokio::test]
async fn a_join_the_sfu_reports_for_someone_with_access_stays() {
    let call = Call::start(false).await;

    call.sfu_reports_join(call.member.id).await;

    let removed = support::wait::holds_within(std::time::Duration::from_millis(300), || {
        call.removed(call.member.id)
    })
    .await;
    assert!(!removed, "a member who may be on the call was removed");
}

/// The log lines the server wrote on its own about `user` being disconnected.
async fn cut_off_lines(call: &Call, user: UserId) -> i64 {
    sqlx::query_scalar(
        "SELECT COUNT(*) FROM moderation_audit_log
          WHERE subject_id = ? AND actor_id IS NULL AND action = 'voice_access_lost' AND reason = ?",
    )
    .bind(user)
    .bind(&call.channel)
    .fetch_one(&call.pool)
    .await
    .unwrap()
}

#[tokio::test]
async fn somebody_a_permission_change_cuts_off_is_in_the_moderation_log_once() {
    let call = Call::start(true).await;
    let member = call.member.id;
    call.overwrite("member", member, Permissions::NONE, Permissions::CONNECT)
        .await;
    wait_until_async("the line", || async {
        cut_off_lines(&call, member).await == 1
    })
    .await;
    assert_eq!(
        call.heartbeat(&call.member.token).await,
        StatusCode::FORBIDDEN
    );
    assert_eq!(cut_off_lines(&call, member).await, 1);
    assert_eq!(cut_off_lines(&call, call.admin.id).await, 0);
}

#[tokio::test]
async fn a_deleted_channel_writes_no_line_about_who_was_on_its_call() {
    let call = Call::start(false).await;
    call.admin("DELETE", &format!("/channels/{}", call.channel), None)
        .await;
    evict_who_lost_access(&call.state).await;
    let lines: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM moderation_audit_log")
        .fetch_one(&call.pool)
        .await
        .unwrap();
    assert_eq!(lines, 0);
}

/// The reason the history gives `token` for the newest line of `action`.
async fn call_line_reason(call: &Call, token: &str, action: &str) -> Value {
    let uri = "/reports/history?limit=20";
    let (status, history) = call_as(&call.router, "GET", uri, token, None).await;
    assert!(status.is_success(), "{status} {history}");
    let lines = history.as_array().unwrap();
    let line = lines.iter().find(|line| line["action"] == action);
    line.unwrap_or_else(|| panic!("no {action} line: {history}"))["reason"].clone()
}

#[tokio::test]
async fn a_call_line_names_its_channel_only_to_who_can_view_it() {
    let call = Call::start(false).await;
    let moderator = register_account(&call.state.store, "moderator").await;
    let role = call
        .state
        .store
        .create_role("readers", Permissions::MANAGE_MESSAGES, false)
        .await
        .unwrap();
    call.state
        .store
        .assign_role(moderator.id, role)
        .await
        .unwrap();
    let kick = format!(
        "/channels/{}/voice/participants/{}/kick",
        call.channel, call.member.id
    );
    call.admin("POST", &kick, None).await;
    let channel = ChannelId(call.channel.parse().unwrap());
    let store = &call.state.store;
    assert!(
        store
            .record_voice_access_lost(call.member.id, channel)
            .await
            .unwrap()
    );
    for action in ["voice_kick", "voice_access_lost"] {
        let seen = call_line_reason(&call, &moderator.token, action).await;
        assert_eq!(seen, "lounge", "{action}");
    }

    call.overwrite(
        "member",
        moderator.id,
        Permissions::NONE,
        Permissions::VIEW_CHANNEL,
    )
    .await;
    for action in ["voice_kick", "voice_access_lost"] {
        let hidden = call_line_reason(&call, &moderator.token, action).await;
        assert_eq!(hidden, "a private channel", "{action}");
        let managed = call_line_reason(&call, &call.admin.token, action).await;
        assert_eq!(managed, "lounge", "{action}");
    }

    // A line written when the name itself was kept.
    sqlx::query("UPDATE moderation_audit_log SET reason = 'lounge' WHERE action = 'voice_kick'")
        .execute(&call.pool)
        .await
        .unwrap();
    let old = call_line_reason(&call, &moderator.token, "voice_kick").await;
    assert_eq!(old, Value::Null);
    let old = call_line_reason(&call, &call.admin.token, "voice_kick").await;
    assert_eq!(old, "lounge");
}

#[tokio::test]
async fn a_call_line_about_a_temporary_room_never_names_its_owner() {
    let call = Call::start(false).await;
    call.overwrite(
        "member",
        call.member.id,
        Permissions::NONE,
        Permissions::CONNECT,
    )
    .await;
    sqlx::query("UPDATE channels SET name = 'member''s room', room_owner_id = ? WHERE id = ?")
        .bind(call.member.id)
        .bind(ChannelId(call.channel.parse().unwrap()))
        .execute(&call.pool)
        .await
        .unwrap();
    evict_who_lost_access(&call.state).await;
    let reason = call_line_reason(&call, &call.admin.token, "voice_access_lost").await;
    assert_eq!(reason, "Voice room");
}

#[tokio::test]
async fn no_line_about_lost_access_for_who_was_removed_or_timed_out() {
    for why in ["removed", "timed out"] {
        let call = Call::start(false).await;
        let (member, admin) = (call.member.id, call.admin.id);
        let store = &call.state.store;
        match why {
            "removed" => drop(store.remove_from_space(member, admin, None).await.unwrap()),
            _ => {
                let until = 4_000_000_000_000;
                store
                    .set_member_timeout(member, until, None, admin)
                    .await
                    .unwrap();
            }
        }
        call.overwrite("member", member, Permissions::NONE, Permissions::CONNECT)
            .await;
        evict_who_lost_access(&call.state).await;
        let channel = ChannelId(call.channel.parse().unwrap());
        assert!(
            !store
                .record_voice_access_lost(member, channel)
                .await
                .unwrap(),
            "{why}"
        );
        assert_eq!(cut_off_lines(&call, member).await, 0, "{why}");
    }
}

#[tokio::test]
async fn the_same_person_cut_off_twice_within_a_minute_is_one_line() {
    let call = Call::start(false).await;
    let channel = ChannelId(call.channel.parse().unwrap());
    let store = &call.state.store;
    let written = |member| store.record_voice_access_lost(member, channel);
    assert!(written(call.member.id).await.unwrap());
    assert!(!written(call.member.id).await.unwrap());
    assert_eq!(cut_off_lines(&call, call.member.id).await, 1);
    sqlx::query("UPDATE moderation_audit_log SET created_at = created_at - 61000")
        .execute(&call.pool)
        .await
        .unwrap();
    assert!(written(call.member.id).await.unwrap());
}
