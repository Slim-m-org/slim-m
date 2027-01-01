// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Raised hands (decision 0173): who may raise and lower one, the order everybody sees, and what
//! becomes of a hand when its owner leaves, drops out or the server starts anew.

use std::time::Duration;

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::http::{self, AppState};
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::{AfkSettings, Store};
use slimm_server::voice::VoiceService;

use crate::support;
use support::app::{Account, call_as, register_account};
use support::fake_sfu::{RecordingRoomService, spawn_sfu};
use support::ws::{connect, read_frame_of_type, serve, settle};

mod switched_off;

struct Rig {
    store: Store,
    state: AppState,
    router: Router,
    room: RecordingRoomService,
    sfu: String,
    admin: Account,
    ana: Account,
    ben: Account,
    lounge: ChannelId,
    _db: support::TestDbGuard,
}

fn server(store: &Store, sfu: &str) -> AppState {
    let voice = VoiceService::for_test(sfu, "key", "a-secret-at-least-32-chars-long!");
    support::app::builder(store.clone()).voice(voice).build()
}

async fn rig() -> Rig {
    let room = RecordingRoomService::default();
    let sfu = spawn_sfu(room.clone()).await;
    let (store, db) = support::new_store("slimm-raised-hands").await;
    let admin = register_account(&store, "admin").await;
    let ana = register_account(&store, "ana").await;
    let ben = register_account(&store, "ben").await;
    let lounge = store.create_channel("lounge", "voice").await.unwrap().id;
    let state = server(&store, &sfu);
    room.seat_in(&named(lounge), &[ana.id, ben.id]);
    Rig {
        router: http::router(state.clone()),
        store,
        state,
        room,
        sfu,
        admin,
        ana,
        ben,
        lounge,
        _db: db,
    }
}

fn named(channel: ChannelId) -> String {
    format!("channel-{channel}")
}

impl Rig {
    async fn raise_in(&self, channel: ChannelId, who: &Account, up: bool) -> (StatusCode, Value) {
        let uri = format!("/channels/{channel}/voice/hand");
        call_as(
            &self.router,
            "PUT",
            &uri,
            &who.token,
            Some(json!({"raised": up})),
        )
        .await
    }

    async fn raise(&self, who: &Account) {
        let (status, body) = self.raise_in(self.lounge, who, true).await;
        assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
    }

    async fn lower_as(&self, who: &Account, whose: &str) -> StatusCode {
        let uri = format!("/channels/{}/voice/hands{whose}", self.lounge);
        call_as(&self.router, "DELETE", &uri, &who.token, None)
            .await
            .0
    }

    /// Whose hand is up with its time, in the order somebody outside the call reads.
    async fn hands(&self) -> Vec<(String, i64)> {
        let uri = format!("/channels/{}/voice/roster", self.lounge);
        let (status, body) = call_as(&self.router, "GET", &uri, &self.admin.token, None).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        let mut hands: Vec<_> = body["participants"]
            .as_array()
            .unwrap()
            .iter()
            .filter_map(|p| {
                let who = p["user_id"].as_str()?.to_owned();
                Some((who, p.get("hand_raised_at")?.as_i64()?))
            })
            .collect();
        hands.sort_by_key(|(_, at)| *at);
        hands
    }

    async fn order(&self) -> Vec<String> {
        self.hands().await.into_iter().map(|(who, _)| who).collect()
    }

    async fn beat(&self, who: &Account, method: &str) {
        let uri = format!("/channels/{}/voice/heartbeat", self.lounge);
        let (status, body) = call_as(&self.router, method, &uri, &who.token, None).await;
        assert!(status.is_success(), "{status} {body}");
    }

    /// The connections of these people dropped and are back, so the room knows nothing about them.
    fn reconnects(&self, who: &[UserId]) {
        self.room.seat_in(&named(self.lounge), who);
        // As the room's own report of a leave does.
        self.state.voice.roster_cache().invalidate(self.lounge);
    }
}

#[tokio::test]
async fn hands_keep_the_order_they_went_up_in_for_somebody_outside_the_call_too() {
    let rig = rig().await;
    rig.raise(&rig.ben).await;
    rig.raise(&rig.ana).await;
    let first = rig.hands().await;
    assert_eq!(
        rig.order().await,
        [rig.ben.id.to_string(), rig.ana.id.to_string()]
    );

    rig.raise(&rig.ben).await;
    assert_eq!(rig.hands().await, first, "raising again keeps the place");

    assert_eq!(
        rig.raise_in(rig.lounge, &rig.ben, false).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(rig.order().await, [rig.ana.id.to_string()]);
}

#[tokio::test]
async fn a_dropped_connection_gets_its_place_back_and_a_goodbye_gives_it_up() {
    let rig = rig().await;
    rig.beat(&rig.ana, "POST").await;
    rig.raise(&rig.ana).await;
    rig.raise(&rig.ben).await;
    let before = rig.hands().await;

    rig.reconnects(&[rig.ben.id, rig.ana.id]);
    assert!(rig.hands().await.is_empty(), "the room forgot both");
    rig.raise(&rig.ben).await;
    rig.raise(&rig.ana).await;
    assert_eq!(rig.hands().await, before);

    rig.beat(&rig.ana, "DELETE").await;
    rig.reconnects(&[rig.ana.id, rig.ben.id]);
    rig.raise(&rig.ben).await;
    // Past the three raises an account has at once.
    tokio::time::sleep(Duration::from_millis(2100)).await;
    rig.raise(&rig.ana).await;
    assert_eq!(
        rig.order().await,
        [rig.ben.id.to_string(), rig.ana.id.to_string()]
    );
}

#[tokio::test]
async fn a_member_on_a_timeout_raises_nothing() {
    let rig = rig().await;
    let uri = format!("/members/{}/timeout", rig.ana.id);
    let body = Some(json!({"duration_seconds": 60}));
    let (status, said) = call_as(&rig.router, "PUT", &uri, &rig.admin.token, body).await;
    assert!(status.is_success(), "{status} {said}");
    let (status, _) = rig.raise_in(rig.lounge, &rig.ana, true).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert!(rig.hands().await.is_empty());
}

#[tokio::test]
async fn a_restarted_server_keeps_the_hands_the_room_still_shows() {
    let mut rig = rig().await;
    rig.raise(&rig.ana).await;
    rig.raise(&rig.ben).await;
    let before = rig.hands().await;

    rig.state = server(&rig.store, &rig.sfu);
    rig.router = http::router(rig.state.clone());
    assert_eq!(rig.hands().await, before);
    rig.raise(&rig.ana).await;
    assert_eq!(rig.hands().await, before);
}

#[tokio::test]
async fn a_listener_may_raise_and_somebody_outside_the_call_may_not() {
    let rig = rig().await;
    rig.store
        .set_member_overwrite(
            rig.lounge,
            rig.ana.id,
            Permissions::NONE,
            Permissions::SPEAK,
        )
        .await
        .unwrap();
    rig.raise(&rig.ana).await;

    let (status, body) = rig.raise_in(rig.lounge, &rig.admin, true).await;
    assert_eq!(
        (status, &body["code"]),
        (StatusCode::CONFLICT, &json!("not_in_call"))
    );

    rig.store
        .set_member_overwrite(
            rig.lounge,
            rig.ben.id,
            Permissions::NONE,
            Permissions::CONNECT,
        )
        .await
        .unwrap();
    let refused = rig.raise_in(rig.lounge, &rig.ben, true).await.0;
    assert_eq!(refused, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn whoever_may_mute_others_lowers_one_hand_or_all_of_them() {
    let rig = rig().await;
    rig.raise(&rig.ana).await;
    rig.raise(&rig.ben).await;
    let bens = format!("/{}", rig.ben.id);
    assert_eq!(rig.lower_as(&rig.ana, &bens).await, StatusCode::FORBIDDEN);
    assert_eq!(rig.lower_as(&rig.ana, "").await, StatusCode::FORBIDDEN);
    assert_eq!(rig.hands().await.len(), 2);

    assert_eq!(
        rig.lower_as(&rig.admin, &bens).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(rig.order().await, [rig.ana.id.to_string()]);
    rig.raise(&rig.ben).await;
    assert_eq!(
        rig.order().await,
        [rig.ana.id.to_string(), rig.ben.id.to_string()],
        "a lowered hand goes to the end"
    );
    assert_eq!(rig.lower_as(&rig.admin, "").await, StatusCode::NO_CONTENT);
    assert!(rig.hands().await.is_empty());
}

#[tokio::test]
async fn no_hands_in_the_afk_channel_or_between_two_people() {
    let rig = rig().await;
    let dm = rig.store.open_dm(rig.ana.id, rig.ben.id).await.unwrap();
    rig.room.seat_in(&named(dm.id), &[rig.ana.id, rig.ben.id]);
    let refused = rig.raise_in(dm.id, &rig.ana, true).await.0;
    assert_eq!(refused, StatusCode::CONFLICT);

    let (group, _) = rig
        .store
        .create_group_dm(rig.ana.id, &[rig.ben.id, rig.admin.id], None, None)
        .await
        .unwrap();
    rig.room
        .seat_in(&named(group.id), &[rig.ana.id, rig.ben.id]);
    let raised = rig.raise_in(group.id, &rig.ana, true).await.0;
    assert_eq!(raised, StatusCode::NO_CONTENT);

    let afk = AfkSettings {
        channel_id: Some(rig.lounge),
        ..Default::default()
    };
    rig.store.set_afk_settings(afk).await.unwrap();
    let refused = rig.raise_in(rig.lounge, &rig.ben, true).await.0;
    assert_eq!(refused, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn a_hand_going_up_and_down_quickly_is_refused_but_always_comes_down() {
    let rig = rig().await;
    for _ in 0..3 {
        rig.raise(&rig.ana).await;
        assert_eq!(
            rig.raise_in(rig.lounge, &rig.ana, false).await.0,
            StatusCode::NO_CONTENT
        );
    }
    let (status, _) = rig.raise_in(rig.lounge, &rig.ana, true).await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS);
    let lowered = rig.raise_in(rig.lounge, &rig.ana, false).await.0;
    assert_eq!(lowered, StatusCode::NO_CONTENT);
}

#[tokio::test]
async fn everyone_who_sees_the_channel_hears_of_a_hand() {
    let rig = rig().await;
    let address = serve(rig.state.clone()).await;
    let session = rig.store.authenticate(&rig.admin.token).await.unwrap();
    let (ticket, _) = rig.store.mint_ws_ticket(&session.unwrap()).await.unwrap();
    let mut socket = connect(address, &ticket).await;
    settle(&mut socket).await;
    rig.raise(&rig.ana).await;
    let frame = read_frame_of_type(&mut socket, "voice.activity").await;
    assert_eq!(frame["channel_id"], rig.lounge.to_string());
}

#[tokio::test]
async fn a_room_service_that_is_away_says_so() {
    let rig = rig().await;
    rig.room.fail_updates(true);
    let refused = rig.raise_in(rig.lounge, &rig.ana, true).await.0;
    assert_eq!(refused, StatusCode::SERVICE_UNAVAILABLE);
}

/// Lowering a hand that is not up, from outside the call, makes nobody read the call again
/// (`voice_self_state::nudge_roster` promises the same for a mute).
#[tokio::test]
async fn a_bystander_lowering_no_hand_reaches_nobody() {
    let rig = rig().await;
    let address = serve(rig.state.clone()).await;
    let session = rig.store.authenticate(&rig.ben.token).await.unwrap();
    let (ticket, _) = rig.store.mint_ws_ticket(&session.unwrap()).await.unwrap();
    let mut socket = connect(address, &ticket).await;
    settle(&mut socket).await;
    rig.room.seat_in(&named(rig.lounge), &[rig.ben.id]);
    let (status, _) = rig.raise_in(rig.lounge, &rig.ana, false).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    support::ws::assert_no_frame_of_type(&mut socket, "voice.activity").await;
}

/// Decision 0173: the server cannot tell the app's own raise on coming back from a press.
#[tokio::test]
async fn a_hand_lowered_while_its_owner_is_away_comes_back_at_the_end() {
    let rig = rig().await;
    rig.raise(&rig.ana).await;
    rig.raise(&rig.ben).await;
    rig.reconnects(&[rig.ben.id]);
    assert_eq!(rig.lower_as(&rig.admin, "").await, StatusCode::NO_CONTENT);
    rig.reconnects(&[rig.ben.id, rig.ana.id]);
    rig.raise(&rig.ben).await;
    rig.raise(&rig.ana).await;
    assert_eq!(
        rig.order().await,
        [rig.ben.id.to_string(), rig.ana.id.to_string()]
    );
}

/// A moderator outside the call, on a server that restarted since the hand went up.
#[tokio::test]
async fn a_hand_only_the_room_knows_is_lowered_and_told() {
    let mut rig = rig().await;
    rig.raise(&rig.ana).await;
    rig.state = server(&rig.store, &rig.sfu);
    rig.router = http::router(rig.state.clone());
    let address = serve(rig.state.clone()).await;
    let session = rig.store.authenticate(&rig.ben.token).await.unwrap();
    let (ticket, _) = rig.store.mint_ws_ticket(&session.unwrap()).await.unwrap();
    let mut socket = connect(address, &ticket).await;
    settle(&mut socket).await;
    let whose = format!("/{}", rig.ana.id);
    assert_eq!(
        rig.lower_as(&rig.admin, &whose).await,
        StatusCode::NO_CONTENT
    );
    read_frame_of_type(&mut socket, "voice.activity").await;
    assert!(rig.hands().await.is_empty());
}

/// Many people at once each get a place of their own.
#[tokio::test]
async fn hands_raised_together_have_distinct_places() {
    let rig = rig().await;
    let mut people = Vec::new();
    for n in 0..12 {
        people.push(register_account(&rig.store, &format!("p{n}")).await);
    }
    let ids: Vec<_> = people.iter().map(|p| p.id).collect();
    rig.room.seat_in(&named(rig.lounge), &ids);
    futures_util::future::join_all(people.iter().map(|p| rig.raise(p))).await;
    let mut times: Vec<_> = rig.hands().await.into_iter().map(|(_, at)| at).collect();
    assert_eq!(times.len(), 12);
    times.dedup();
    assert_eq!(times.len(), 12);
}

/// A timeout takes the hand down with its owner.
#[tokio::test]
async fn a_timeout_gives_the_place_up() {
    let rig = rig().await;
    rig.beat(&rig.ana, "POST").await;
    rig.raise(&rig.ana).await;
    let first = rig.hands().await[0].1;
    let uri = format!("/members/{}/timeout", rig.ana.id);
    let body = Some(json!({"duration_seconds": 60}));
    call_as(&rig.router, "PUT", &uri, &rig.admin.token, body).await;
    tokio::time::sleep(Duration::from_millis(300)).await;
    call_as(&rig.router, "DELETE", &uri, &rig.admin.token, None).await;
    rig.reconnects(&[rig.ana.id]);
    rig.raise(&rig.ana).await;
    assert!(rig.hands().await[0].1 > first, "the old place was kept");
}
