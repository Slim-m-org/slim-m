// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How long the roster says a call has been going, read from the recorded joins and leaves so it
//! holds when the person who started the call leaves it.

use std::sync::Arc;

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::presence::Visibility;
use slimm_server::store::{Store, VoiceEventKind};
use slimm_server::voice::VoiceService;
use tower::ServiceExt;

use super::voice_roster::{app, member, spawn_room_service, voice_at};
use crate::support;
use support::app::{json_body, request_bare as request};

const MINUTE: i64 = 60_000;

struct Person {
    token: String,
    id: UserId,
}

struct Call {
    store: Store,
    channel: ChannelId,
    now: i64,
    _guard: support::TestDbGuard,
}

impl Call {
    async fn new() -> Self {
        let (store, guard) = support::new_store("slimm-voice-call-age-test").await;
        store
            .create_role("everyone", Permissions::VIEW_CHANNEL, true)
            .await
            .unwrap();
        let channel = store.create_channel("general", "voice").await.unwrap().id;
        Self {
            store,
            channel,
            now: std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_millis() as i64,
            _guard: guard,
        }
    }

    async fn person(&self, name: &str) -> Person {
        let (token, id) = member(&self.store, name).await;
        Person {
            token,
            id: UserId(id.parse().unwrap()),
        }
    }

    /// Records what the webhook reported `minutes` ago.
    async fn saw(&self, minutes: i64, who: &Person, kind: VoiceEventKind) {
        let at = self.now - minutes * MINUTE;
        self.store
            .record_voice_event(self.channel, who.id, kind, at)
            .await
            .unwrap();
    }

    /// How the room service lists somebody whose own connection began `minutes` ago.
    fn listed(&self, who: &Person, minutes: i64) -> Value {
        let joined = self.now - minutes * MINUTE;
        json!({ "identity": who.id.to_string(), "joinedAtMs": joined.to_string() })
    }

    /// The call's age in whole minutes, as `viewer` reads it with `listed` connected.
    async fn age_for(&self, viewer: &Person, listed: &[Value]) -> i64 {
        let voice = voice_at(&spawn_room_service(json!(listed)).await);
        let response = app(self.store.clone(), voice)
            .oneshot(request(
                "GET",
                &format!("/channels/{}/voice/roster", self.channel),
                Some(&viewer.token),
            ))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        let age = json_body(response).await["call_age_ms"].as_i64().unwrap();
        age / MINUTE
    }
}

#[tokio::test]
async fn the_call_age_survives_the_starter_leaving_and_rejoining() {
    use VoiceEventKind::{Joined, Left};
    let call = Call::new().await;
    let (ivo, juno) = (call.person("ivo").await, call.person("juno").await);
    call.saw(6, &ivo, Joined).await;
    call.saw(5, &juno, Joined).await;
    call.saw(2, &ivo, Left).await;

    let without_ivo = [call.listed(&juno, 5)];
    assert_eq!(call.age_for(&juno, &without_ivo).await, 6, "ivo left");

    call.saw(1, &ivo, Joined).await;
    let both = [call.listed(&juno, 5), call.listed(&ivo, 1)];
    assert_eq!(call.age_for(&ivo, &both).await, 6);
    assert_eq!(call.age_for(&juno, &both).await, 6, "both read the same");
}

#[tokio::test]
async fn a_call_after_an_empty_room_starts_its_age_again() {
    use VoiceEventKind::{Joined, Left};
    let call = Call::new().await;
    let (ivo, juno) = (call.person("ivo").await, call.person("juno").await);
    call.saw(90, &ivo, Joined).await;
    call.saw(30, &ivo, Left).await;
    call.saw(4, &juno, Joined).await;

    let listed = [call.listed(&juno, 4)];
    assert_eq!(call.age_for(&juno, &listed).await, 4);
}

/// A leave webhook lost to a restart would otherwise count that person as inside for 30 days.
#[tokio::test]
async fn a_leave_that_was_never_recorded_does_not_stretch_a_later_call() {
    use VoiceEventKind::{Joined, Left};
    const DAY: i64 = 24 * 60;
    let call = Call::new().await;
    let (ivo, juno) = (call.person("ivo").await, call.person("juno").await);
    call.saw(3 * DAY, &ivo, Joined).await;
    call.saw(3 * DAY - 5, &juno, Joined).await;
    call.saw(3 * DAY - 50, &juno, Left).await;
    call.saw(4, &juno, Joined).await;

    let listed = [call.listed(&juno, 4)];
    assert_eq!(call.age_for(&juno, &listed).await, 4);
}

#[tokio::test]
async fn a_members_own_lost_leave_does_not_stretch_their_next_call() {
    let call = Call::new().await;
    let juno = call.person("juno").await;
    call.saw(3 * 24 * 60, &juno, VoiceEventKind::Joined).await;
    call.saw(4, &juno, VoiceEventKind::Joined).await;

    let listed = [call.listed(&juno, 4)];
    assert_eq!(call.age_for(&juno, &listed).await, 4);
}

/// The call can outlast everyone who was in it at the start, one hand-over after another.
#[tokio::test]
async fn the_call_age_follows_a_chain_of_members_who_have_all_left() {
    use VoiceEventKind::{Joined, Left};
    let call = Call::new().await;
    let (ivo, juno) = (call.person("ivo").await, call.person("juno").await);
    let kit = call.person("kit").await;
    call.saw(50, &ivo, Joined).await;
    call.saw(30, &juno, Joined).await;
    call.saw(25, &ivo, Left).await;
    call.saw(10, &kit, Joined).await;
    call.saw(5, &juno, Left).await;

    let listed = [call.listed(&kit, 10)];
    assert_eq!(call.age_for(&kit, &listed).await, 50);
}

/// The shown age must not tell a viewer that somebody hidden was there before anyone they see.
#[tokio::test]
async fn the_call_age_never_counts_time_only_a_hidden_member_was_there() {
    let call = Call::new().await;
    let (hal, juno) = (call.person("hal").await, call.person("juno").await);
    call.store
        .set_presence_visibility(hal.id, Visibility::Hidden)
        .await
        .unwrap();
    call.saw(10, &hal, VoiceEventKind::Joined).await;
    call.saw(2, &juno, VoiceEventKind::Joined).await;

    let listed = [call.listed(&hal, 10), call.listed(&juno, 2)];
    assert_eq!(call.age_for(&juno, &listed).await, 2);
    assert_eq!(call.age_for(&hal, &listed).await, 10);
}

/// A busy channel holds thousands of events, so every viewer re-reading them on each change is felt.
#[tokio::test]
async fn polled_rosters_share_one_history_read_until_the_room_changes() {
    let call = Call::new().await;
    let cache = VoiceService::disabled().roster_cache();
    let read = || cache.voice_events(&call.store, call.channel);
    let first = read().await.unwrap();
    let second = read().await.unwrap();
    assert!(Arc::ptr_eq(&first, &second), "a second viewer reuses it");
    cache.invalidate(call.channel);
    let after = read().await.unwrap();
    assert!(!Arc::ptr_eq(&first, &after), "a change reads it again");
}
