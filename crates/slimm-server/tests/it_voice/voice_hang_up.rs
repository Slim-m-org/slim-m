// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A person who hung up is not put back into the call: not by a client rejoining itself, not by
//! a restart of the server, and not by the SFU letting a device walk back in on a renewed token.

use std::time::Duration;

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::http::{self, AppState};
use slimm_server::ids::UserId;
use slimm_server::store::Store;
use slimm_server::voice::VoiceService;
use tower::ServiceExt;

use crate::support;
use support::app::{Account, call_as, register_account};
use support::fake_sfu::{RecordingRoomService, spawn_sfu};
use support::livekit_webhook::webhook_request;
use support::wait::{holds_within, wait_until};

const SFU_KEY: &str = "key";
const SFU_SECRET: &str = "a-secret-at-least-32-chars-long!";

struct World {
    recorder: RecordingRoomService,
    sfu_url: String,
    store: Store,
    pool: sqlx::SqlitePool,
    router: Router,
    state: AppState,
    admin: Account,
    phone: String,
    lounge: String,
    den: String,
    _db: support::TestDbGuard,
}

fn app(store: Store, sfu_url: &str) -> (AppState, Router) {
    let voice = VoiceService::for_test(sfu_url, SFU_KEY, SFU_SECRET);
    let state = support::app::builder(store).voice(voice).build();
    let router = http::router(state.clone());
    (state, router)
}

impl World {
    async fn start() -> Self {
        let recorder = RecordingRoomService::default();
        let sfu_url = spawn_sfu(recorder.clone()).await;
        let (store, pool, db) = support::new_store_with_pool("slimm-voice-hang-up").await;
        let admin = register_account(&store, "admin").await;
        let phone = store.open_session(admin.id, "phone").await.unwrap();
        let (state, router) = app(store.clone(), &sfu_url);
        let mut world = Self {
            recorder,
            sfu_url,
            store,
            pool,
            router,
            state,
            admin,
            phone: phone.access_token,
            lounge: String::new(),
            den: String::new(),
            _db: db,
        };
        world.lounge = world.voice_channel("lounge").await;
        world.den = world.voice_channel("den").await;
        world
    }

    /// The server restarted: everything it held in memory is gone, the database stays.
    fn restart(&mut self) {
        (self.state, self.router) = app(self.store.clone(), &self.sfu_url);
    }

    fn me(&self) -> UserId {
        self.admin.id
    }

    fn computer(&self) -> String {
        self.admin.token.clone()
    }

    async fn voice_channel(&self, name: &str) -> String {
        let body = json!({ "name": name, "kind": "voice" });
        let token = &self.admin.token;
        let (status, body) = call_as(&self.router, "POST", "/channels", token, Some(body)).await;
        assert!(status.is_success(), "create channel: {status} {body}");
        body["id"].as_str().unwrap().to_owned()
    }

    async fn asks(&self, channel: &str, token: &str, query: &str) -> (StatusCode, Value) {
        let uri = format!("/channels/{channel}/voice/token{query}");
        call_as(&self.router, "POST", &uri, token, None).await
    }

    async fn press(&self, channel: &str, token: &str) {
        let (status, body) = self.asks(channel, token, "").await;
        assert_eq!(status, StatusCode::OK, "{body}");
    }

    async fn joins(&self, channel: &str, token: &str) {
        self.press(channel, token).await;
        self.beats(channel, token).await;
    }

    async fn beats(&self, channel: &str, token: &str) {
        let uri = format!("/channels/{channel}/voice/heartbeat");
        let (status, _) = call_as(&self.router, "POST", &uri, token, None).await;
        assert_eq!(status, StatusCode::NO_CONTENT);
    }

    async fn hangs_up(&self, channel: &str, token: &str) {
        let uri = format!("/channels/{channel}/voice/heartbeat");
        let (status, _) = call_as(&self.router, "DELETE", &uri, token, None).await;
        assert_eq!(status, StatusCode::NO_CONTENT);
    }

    async fn stays_out(&self, channel: &str, token: &str, query: &str) {
        let (status, body) = self.asks(channel, token, query).await;
        assert_eq!(status, StatusCode::CONFLICT, "{body}");
        assert_eq!(body["code"], "on_call_elsewhere");
    }

    async fn comes_back(&self, channel: &str, token: &str) {
        let (status, body) = self.asks(channel, token, "?automatic=true").await;
        assert_eq!(status, StatusCode::OK, "{body}");
        assert_eq!(body["comeback_checked"], true);
    }

    /// As for a call that began before this server kept a record of who chose it.
    async fn forgets_every_choice(&self) {
        sqlx::query("DELETE FROM voice_call_choices")
            .execute(&self.pool)
            .await
            .unwrap();
    }

    async fn ages_the_choice(&self, by_ms: i64) {
        sqlx::query("UPDATE voice_call_choices SET changed_at = changed_at - ?")
            .bind(by_ms)
            .execute(&self.pool)
            .await
            .unwrap();
    }

    /// The SFU lists a connection of the admin's in `channel`, made with `minted`.
    fn sfu_lists(&self, channel: &str, minted: &Value, sid: &str) -> Value {
        let participant = json!({
            "identity": self.me().to_string(),
            "sid": sid,
            "attributes": attributes(minted),
        });
        let room = format!("channel-{channel}");
        self.recorder
            .seat_in_listing(&room, vec![participant.clone()]);
        participant
    }

    /// The SFU lists that connection and reports it as just joined.
    async fn sfu_lets_in(&self, channel: &str, minted: &Value, sid: &str) {
        let participant = self.sfu_lists(channel, minted, sid);
        let body = json!({
            "event": "participant_joined",
            "room": { "name": format!("channel-{channel}") },
            "participant": participant,
        });
        let request = webhook_request(body, SFU_KEY, SFU_SECRET);
        let response = self.router.clone().oneshot(request).await.unwrap();
        assert_eq!(response.status(), StatusCode::NO_CONTENT);
    }

    fn was_removed(&self, channel: &str) -> bool {
        let room = format!("channel-{channel}");
        let me = self.me().to_string();
        let removed = self.recorder.removed.lock().unwrap();
        removed
            .iter()
            .any(|c| c["room"] == room.as_str() && c["identity"] == me.as_str())
    }

    async fn is_taken_out(&self, channel: &str) {
        wait_until("the connection is taken out of the call", || {
            self.was_removed(channel)
        })
        .await;
    }

    async fn is_left_in(&self, channel: &str) {
        let removed = holds_within(Duration::from_millis(300), || self.was_removed(channel)).await;
        assert!(!removed, "a connection that belongs there was taken out");
    }
}

/// The participant attributes the SFU copies out of a token.
fn attributes(minted: &Value) -> Value {
    use base64::Engine;
    let jwt = minted["token"].as_str().unwrap();
    let claims = jwt.split('.').nth(1).unwrap();
    let claims = base64::engine::general_purpose::URL_SAFE_NO_PAD
        .decode(claims)
        .unwrap();
    serde_json::from_slice::<Value>(&claims).unwrap()["attributes"].clone()
}

/// A call moved to the phone and hung up there within seconds: the computer stays out.
#[tokio::test]
async fn the_device_that_lost_the_call_stays_out_after_a_hang_up_on_the_other() {
    let world = World::start().await;
    let (computer, phone) = (world.computer(), world.phone.clone());
    world.joins(&world.lounge, &computer).await;
    world.joins(&world.lounge, &phone).await;
    world.hangs_up(&world.lounge, &phone).await;

    world
        .stays_out(&world.lounge, &computer, "?automatic=true")
        .await;
    world
        .stays_out(&world.lounge, &phone, "?automatic=true")
        .await;

    world.joins(&world.lounge, &computer).await;
    world.comes_back(&world.lounge, &computer).await;
}

/// The hang-up itself, with no other device in the story: nothing the client does alone undoes it.
#[tokio::test]
async fn a_device_that_hung_up_does_not_come_back_by_itself() {
    let world = World::start().await;
    let computer = world.computer();
    world.joins(&world.lounge, &computer).await;
    world.hangs_up(&world.lounge, &computer).await;

    world
        .stays_out(&world.lounge, &computer, "?automatic=true")
        .await;
}

/// A hang-up on another device that only showed the call ends it for the person all the same.
#[tokio::test]
async fn a_hang_up_on_any_device_stops_every_comeback() {
    let world = World::start().await;
    let (computer, phone) = (world.computer(), world.phone.clone());
    world.joins(&world.lounge, &computer).await;
    world.hangs_up(&world.lounge, &phone).await;

    world
        .stays_out(&world.lounge, &computer, "?automatic=true")
        .await;
}

/// Leaving one call for another is no hang-up of the new one.
#[tokio::test]
async fn the_goodbye_of_a_switch_leaves_the_new_call_alone() {
    let world = World::start().await;
    let computer = world.computer();
    world.joins(&world.lounge, &computer).await;
    world.press(&world.den, &computer).await;
    world.hangs_up(&world.lounge, &computer).await;

    world.comes_back(&world.den, &computer).await;
}

#[tokio::test]
async fn a_restart_of_the_server_remembers_the_hang_up() {
    let mut world = World::start().await;
    let computer = world.computer();
    world.joins(&world.lounge, &computer).await;
    world.hangs_up(&world.lounge, &computer).await;

    world.restart();

    world
        .stays_out(&world.lounge, &computer, "?automatic=true")
        .await;
}

#[tokio::test]
async fn a_restart_of_the_server_remembers_the_device_that_took_the_call() {
    let mut world = World::start().await;
    let (computer, phone) = (world.computer(), world.phone.clone());
    world.joins(&world.lounge, &computer).await;
    world.joins(&world.lounge, &phone).await;

    world.restart();

    world
        .stays_out(&world.lounge, &computer, "?automatic=true")
        .await;
    world.comes_back(&world.lounge, &phone).await;
}

/// The device's own dropped connection still comes back, across a restart too.
#[tokio::test]
async fn a_restart_of_the_server_still_lets_a_dropped_device_back() {
    let mut world = World::start().await;
    let computer = world.computer();
    world.joins(&world.lounge, &computer).await;

    world.restart();

    world.comes_back(&world.lounge, &computer).await;
}

/// Nothing on record says the call is this device's, so it asks its person.
#[tokio::test]
async fn a_comeback_with_nothing_on_record_is_refused() {
    let world = World::start().await;

    world
        .stays_out(&world.lounge, &world.computer(), "?automatic=true")
        .await;
}

/// Two tabs of one browser share a session, and are two places all the same.
#[tokio::test]
async fn a_tab_that_lost_the_call_stays_out_while_the_other_beats() {
    let world = World::start().await;
    let computer = world.computer();
    let (status, _) = world.asks(&world.lounge, &computer, "?tab=aa").await;
    assert_eq!(status, StatusCode::OK);
    let (status, _) = world.asks(&world.lounge, &computer, "?tab=bb").await;
    assert_eq!(status, StatusCode::OK);

    world
        .stays_out(&world.lounge, &computer, "?automatic=true&tab=aa")
        .await;
}

/// A join the person asked for before the server could be reached is made later: not if they
/// hung up elsewhere in between.
#[tokio::test]
async fn a_delayed_join_gives_way_to_a_hang_up_made_since_the_press() {
    let world = World::start().await;
    let (computer, phone) = (world.computer(), world.phone.clone());
    world.joins(&world.lounge, &phone).await;
    world.hangs_up(&world.lounge, &phone).await;

    world
        .stays_out(&world.lounge, &computer, "?waited_ms=60000")
        .await;

    tokio::time::sleep(Duration::from_millis(20)).await;
    let (status, body) = world.asks(&world.lounge, &computer, "?waited_ms=1").await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

/// The SDK reconnects on a token the SFU renewed and never asks this server.
#[tokio::test]
async fn a_connection_that_walks_back_in_after_a_hang_up_is_taken_out() {
    let world = World::start().await;
    let computer = world.computer();
    let (_, minted) = world.asks(&world.lounge, &computer, "").await;
    world.hangs_up(&world.lounge, &computer).await;

    world.sfu_lets_in(&world.lounge, &minted, "PA_2").await;

    world.is_taken_out(&world.lounge).await;
}

#[tokio::test]
async fn a_connection_that_walks_back_in_after_a_takeover_is_taken_out() {
    let mut world = World::start().await;
    let (computer, phone) = (world.computer(), world.phone.clone());
    let (_, minted) = world.asks(&world.lounge, &computer, "").await;
    world.joins(&world.lounge, &phone).await;
    world.restart();

    world.sfu_lets_in(&world.lounge, &minted, "PA_2").await;

    world.is_taken_out(&world.lounge).await;
}

/// The same device reconnecting is the call it holds, so it stays.
#[tokio::test]
async fn a_reconnect_of_the_device_that_holds_the_call_is_left_in() {
    let mut world = World::start().await;
    let computer = world.computer();
    let (_, minted) = world.asks(&world.lounge, &computer, "").await;
    world.restart();

    world.sfu_lets_in(&world.lounge, &minted, "PA_2").await;

    world.is_left_in(&world.lounge).await;
}

/// A moderator's move carries the call: only the device that holds it may follow.
#[tokio::test]
async fn only_the_device_that_holds_a_call_follows_a_move() {
    let world = World::start().await;
    let (computer, phone) = (world.computer(), world.phone.clone());
    world.joins(&world.lounge, &computer).await;
    world.joins(&world.lounge, &phone).await;
    let participant = json!({ "identity": world.me().to_string(), "sid": "PA_1" });
    world
        .recorder
        .seat_in_listing(&format!("channel-{}", world.lounge), vec![participant]);
    let uri = format!(
        "/channels/{}/voice/participants/{}/move",
        world.lounge,
        world.me()
    );
    let body = json!({ "to_channel_id": world.den });
    let admin = &world.admin.token;
    let (status, body) = call_as(&world.router, "POST", &uri, admin, Some(body)).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");

    world.stays_out(&world.den, &computer, "?moved=true").await;
    let (status, body) = world.asks(&world.den, &phone, "?moved=true").await;
    assert_eq!(status, StatusCode::OK, "{body}");
    world.comes_back(&world.den, &phone).await;
}

/// Joining on the phone and hanging up the computer a moment later: the phone keeps the call.
#[tokio::test]
async fn a_hang_up_on_the_device_left_behind_does_not_end_the_call_that_moved() {
    let world = World::start().await;
    let (computer, phone) = (world.computer(), world.phone.clone());
    world.joins(&world.lounge, &computer).await;
    let (_, minted) = world.asks(&world.lounge, &phone, "").await;
    world.hangs_up(&world.lounge, &computer).await;

    world.sfu_lets_in(&world.lounge, &minted, "PA_2").await;

    world.is_left_in(&world.lounge).await;
    world
        .stays_out(&world.lounge, &computer, "?automatic=true")
        .await;
}

/// A goodbye held up on a slow network says when the person hung up, so a join made since stays.
#[tokio::test]
async fn a_late_goodbye_does_not_end_a_call_joined_since() {
    let world = World::start().await;
    let computer = world.computer();
    let (_, minted) = world.asks(&world.lounge, &computer, "").await;
    let late = format!("/channels/{}/voice/heartbeat?left_ms=5000", world.lounge);
    let (status, _) = call_as(&world.router, "DELETE", &late, &computer, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);

    world.sfu_lets_in(&world.lounge, &minted, "PA_2").await;

    world.is_left_in(&world.lounge).await;
    world.comes_back(&world.lounge, &computer).await;
}

/// The hang-up of a call that began before anything was recorded counts like any other.
#[tokio::test]
async fn a_hang_up_with_nothing_on_record_is_remembered() {
    let world = World::start().await;
    let (computer, phone) = (world.computer(), world.phone.clone());
    let (_, minted) = world.asks(&world.lounge, &computer, "").await;
    world.forgets_every_choice().await;
    world.hangs_up(&world.lounge, &phone).await;

    world.sfu_lets_in(&world.lounge, &minted, "PA_2").await;

    world.is_taken_out(&world.lounge).await;
    world
        .stays_out(&world.lounge, &computer, "?automatic=true")
        .await;
}

/// A call under way while the server learns to keep the record goes on: its device is in the room.
#[tokio::test]
async fn a_device_seen_in_the_room_needs_no_record() {
    let world = World::start().await;
    let (computer, phone) = (world.computer(), world.phone.clone());
    let (_, minted) = world.asks(&world.lounge, &computer, "").await;
    world.sfu_lets_in(&world.lounge, &minted, "PA_1").await;
    world.forgets_every_choice().await;

    world
        .stays_out(&world.lounge, &phone, "?automatic=true")
        .await;
    world.comes_back(&world.lounge, &computer).await;
    world.hangs_up(&world.lounge, &computer).await;
    world
        .stays_out(&world.lounge, &computer, "?automatic=true")
        .await;
}

/// The join webhook can be lost, or not set up: the walk-in's own heartbeat gives it away.
#[tokio::test]
async fn a_walk_in_without_a_webhook_is_taken_out_at_its_heartbeat() {
    let world = World::start().await;
    let (computer, phone) = (world.computer(), world.phone.clone());
    let (_, minted) = world.asks(&world.lounge, &computer, "").await;
    world.joins(&world.lounge, &phone).await;
    world.hangs_up(&world.lounge, &phone).await;
    world.sfu_lists(&world.lounge, &minted, "PA_2");

    world.beats(&world.lounge, &computer).await;

    world.is_taken_out(&world.lounge).await;
}

/// After a restart every heartbeat is a first one, which must not cost anybody their call.
#[tokio::test]
async fn a_heartbeat_after_a_restart_leaves_the_call_alone() {
    let mut world = World::start().await;
    let computer = world.computer();
    let (_, minted) = world.asks(&world.lounge, &computer, "").await;
    world.sfu_lists(&world.lounge, &minted, "PA_1");
    world.restart();

    world.beats(&world.lounge, &computer).await;

    world.is_left_in(&world.lounge).await;
}

/// The record is kept no longer than it can matter.
#[tokio::test]
async fn an_old_hang_up_is_forgotten() {
    const HOUR_MS: i64 = 60 * 60 * 1000;
    let world = World::start().await;
    let computer = world.computer();
    world.joins(&world.lounge, &computer).await;
    world.ages_the_choice(25 * HOUR_MS).await;
    slimm_server::run_voice_session_sweep_pass(&world.store).await;
    assert!(world.store.call_choice(world.me()).await.unwrap().is_some());

    world.hangs_up(&world.lounge, &computer).await;
    slimm_server::run_voice_session_sweep_pass(&world.store).await;
    assert!(world.store.call_choice(world.me()).await.unwrap().is_some());

    world.ages_the_choice(25 * HOUR_MS).await;
    slimm_server::run_voice_session_sweep_pass(&world.store).await;
    assert!(world.store.call_choice(world.me()).await.unwrap().is_none());
}
