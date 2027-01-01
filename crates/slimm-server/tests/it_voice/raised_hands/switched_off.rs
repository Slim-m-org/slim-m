// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The Space's switch for raised hands: what it refuses, and what becomes of hands that are up.

use std::time::Instant;

use super::*;
use crate::support::ws::{Client, read_frame};

fn switch(on: bool) -> Option<Value> {
    Some(json!({"raised_hands_enabled": on}))
}

impl Rig {
    async fn set_switch(&self, who: &Account, on: bool) -> (StatusCode, Value) {
        call_as(
            &self.router,
            "PATCH",
            "/space/settings",
            &who.token,
            switch(on),
        )
        .await
    }

    /// A live socket that has already heard of everything that happened, the delayed second
    /// notice after a burst of hands included.
    async fn socket_once_told(&self, who: &Account) -> Client {
        let address = serve(self.state.clone()).await;
        let session = self.store.authenticate(&who.token).await.unwrap();
        let (ticket, _) = self.store.mint_ws_ticket(&session.unwrap()).await.unwrap();
        let mut socket = connect(address, &ticket).await;
        tokio::time::sleep(Duration::from_millis(1100)).await;
        settle(&mut socket).await;
        socket
    }

    fn room_was_shown_a_hand(&self) -> bool {
        let updates = self.room.updates.lock().unwrap();
        updates.iter().any(|update| {
            !matches!(
                update["attributes"]["hand_raised_at"].as_str(),
                None | Some("")
            )
        })
    }

    async fn version(&self) -> Value {
        call_as(&self.router, "GET", "/version", &self.ben.token, None)
            .await
            .1
    }
}

fn lists_hands(version: &Value) -> bool {
    let listed = version["capabilities"].as_array().unwrap();
    listed.contains(&json!("raised_hands"))
}

/// Off holds for the owner too, and an app from before the switch stops offering the hand.
#[tokio::test]
async fn a_space_that_switched_hands_off_refuses_even_the_owner_and_says_so() {
    let rig = rig().await;
    rig.room.seat_in(&named(rig.lounge), &[rig.admin.id]);
    let version = rig.version().await;
    assert_eq!(version["raised_hands_enabled"], true, "a Space has them");
    assert!(lists_hands(&version));

    assert_eq!(
        rig.set_switch(&rig.ana, false).await.0,
        StatusCode::FORBIDDEN
    );
    let (status, body) = rig.set_switch(&rig.admin, false).await;
    assert_eq!(
        (status, &body["raised_hands_enabled"]),
        (StatusCode::OK, &json!(false))
    );
    let version = rig.version().await;
    assert_eq!(version["raised_hands_enabled"], false);
    assert!(!lists_hands(&version));

    let (status, body) = rig.raise_in(rig.lounge, &rig.admin, true).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(body["code"], "raised_hands_off");
    assert!(!rig.room_was_shown_a_hand(), "not even for a moment");
    assert!(rig.hands().await.is_empty());
    let lowered = rig.raise_in(rig.lounge, &rig.admin, false).await.0;
    assert_eq!(lowered, StatusCode::NO_CONTENT, "down is always allowed");

    rig.set_switch(&rig.admin, true).await;
    assert!(lists_hands(&rig.version().await));
    rig.raise(&rig.admin).await;
}

/// Every running call, and nothing but its hands.
#[tokio::test]
async fn switching_hands_off_lowers_those_that_are_up_in_every_call_at_once() {
    let rig = rig().await;
    let den = rig.store.create_channel("den", "voice").await.unwrap().id;
    rig.room.seat_in(&named(den), &[rig.admin.id]);
    rig.beat(&rig.ana, "POST").await;
    let uri = format!("/channels/{den}/voice/heartbeat");
    call_as(&rig.router, "POST", &uri, &rig.admin.token, None).await;
    rig.raise(&rig.ana).await;
    rig.raise(&rig.ben).await;
    let raised = rig.raise_in(den, &rig.admin, true).await.0;
    assert_eq!(raised, StatusCode::NO_CONTENT);

    let mut socket = rig.socket_once_told(&rig.ben).await;
    assert_eq!(rig.set_switch(&rig.admin, false).await.0, StatusCode::OK);
    let mut calls = vec![rig.lounge.to_string(), den.to_string()];
    let mut has_heard_of_the_setting = false;
    while !calls.is_empty() || !has_heard_of_the_setting {
        let frame = read_frame(&mut socket).await;
        has_heard_of_the_setting |= frame["type"] == "space.settings_changed";
        if frame["type"] == "voice.activity" {
            calls.retain(|call| frame["channel_id"] != call.as_str());
        }
    }
    assert!(rig.hands().await.is_empty());
    let in_den = rig.state.voice.list_participants(den).await.unwrap();
    assert!(in_den.iter().all(|p| p.hand_raised_at.is_none()));
}

/// The setting is saved although the room service is away, and other settings lower nobody's hand.
#[tokio::test]
async fn a_room_service_that_is_away_does_not_hold_the_switch_up() {
    let rig = rig().await;
    rig.beat(&rig.ana, "POST").await;
    rig.raise(&rig.ana).await;
    let other = Some(json!({"soundboard_enabled": false}));
    call_as(
        &rig.router,
        "PATCH",
        "/space/settings",
        &rig.admin.token,
        other,
    )
    .await;
    assert_eq!(rig.order().await, [rig.ana.id.to_string()]);
    rig.room.fail_listings(true);
    assert_eq!(rig.set_switch(&rig.admin, false).await.0, StatusCode::OK);
    assert_eq!(rig.version().await["raised_hands_enabled"], false);
}

/// A raise on its way while the switch goes off leaves no hand behind.
#[tokio::test]
async fn a_raise_that_crosses_the_switch_comes_down_again() {
    let rig = rig().await;
    rig.beat(&rig.ana, "POST").await;
    rig.room.delay_updates(Duration::from_millis(400));
    let crossing = async {
        tokio::time::sleep(Duration::from_millis(150)).await;
        // Without the pass over running calls, as when it had already read the room.
        let patch = slimm_server::store::SpaceSettingsPatch {
            raised_hands_enabled: Some(false),
            ..Default::default()
        };
        rig.store.apply_space_settings(&patch).await.unwrap();
    };
    let ((status, body), ()) = tokio::join!(rig.raise_in(rig.lounge, &rig.ana, true), crossing);
    assert_eq!(
        (status, &body["code"]),
        (StatusCode::FORBIDDEN, &json!("raised_hands_off"))
    );
    assert!(rig.hands().await.is_empty());
}

/// One hand the room service refuses to lower holds up neither the others nor the news of them.
#[tokio::test]
async fn a_refused_hand_does_not_keep_the_others_up_or_untold() {
    let rig = rig().await;
    rig.beat(&rig.ana, "POST").await;
    rig.raise(&rig.ana).await;
    rig.raise(&rig.ben).await;
    let mut socket = rig.socket_once_told(&rig.admin).await;
    rig.room.refuse_updates_of(rig.ana.id, usize::MAX);
    assert_eq!(rig.set_switch(&rig.admin, false).await.0, StatusCode::OK);
    read_frame_of_type(&mut socket, "voice.activity").await;
    assert_eq!(rig.order().await, [rig.ana.id.to_string()]);
}

#[tokio::test]
async fn a_hand_refused_once_is_lowered_on_the_second_try() {
    let rig = rig().await;
    rig.beat(&rig.ana, "POST").await;
    rig.raise(&rig.ana).await;
    rig.room.refuse_updates_of(rig.ana.id, 1);
    assert_eq!(rig.set_switch(&rig.admin, false).await.0, StatusCode::OK);
    assert!(rig.hands().await.is_empty());
}

/// "Lower all" tells of the hands that went down and still says that one did not.
#[tokio::test]
async fn lowering_all_reports_the_one_refused_and_tells_of_the_others() {
    let rig = rig().await;
    rig.raise(&rig.ana).await;
    rig.raise(&rig.ben).await;
    let mut socket = rig.socket_once_told(&rig.admin).await;
    rig.room.refuse_updates_of(rig.ana.id, 1);
    let refused = rig.lower_as(&rig.admin, "").await;
    assert_eq!(refused, StatusCode::SERVICE_UNAVAILABLE);
    read_frame_of_type(&mut socket, "voice.activity").await;
    assert_eq!(rig.order().await, [rig.ana.id.to_string()]);
}

/// The setting is answered for although a call takes long, and its hands go down all the same.
#[tokio::test]
async fn a_slow_room_service_does_not_keep_the_admin_waiting() {
    let rig = rig().await;
    rig.beat(&rig.ana, "POST").await;
    rig.raise(&rig.ana).await;
    let listing = Duration::from_millis(4500);
    rig.room.delay_listing(listing);
    let asked = Instant::now();
    assert_eq!(rig.set_switch(&rig.admin, false).await.0, StatusCode::OK);
    assert!(asked.elapsed() < listing, "{:?}", asked.elapsed());
    rig.room.delay_listing(Duration::ZERO);
    tokio::time::timeout(Duration::from_secs(20), async {
        while !rig.hands().await.is_empty() {
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
    })
    .await
    .expect("the hand stayed up");
}

/// The new process knows of a call only once somebody in it beats, so the switch missed this one.
#[tokio::test]
async fn hands_the_switch_missed_after_a_restart_go_down_with_the_first_beat() {
    let mut rig = rig().await;
    rig.beat(&rig.ana, "POST").await;
    rig.raise(&rig.ana).await;
    rig.raise(&rig.ben).await;
    rig.state = server(&rig.store, &rig.sfu);
    rig.router = http::router(rig.state.clone());
    assert_eq!(rig.set_switch(&rig.admin, false).await.0, StatusCode::OK);
    rig.beat(&rig.ana, "POST").await;
    tokio::time::timeout(Duration::from_secs(10), async {
        while !rig.hands().await.is_empty() {
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    })
    .await
    .expect("nobody can lower these hands any more");
}
