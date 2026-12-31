// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A caller whose ring ended the call: an app that missed it does not bring them back.

use std::time::{Duration, Instant};

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::sweep_stale_call_rings_at;
use slimm_server::voice::RING_TIMEOUT;

use super::World;
use crate::support::app::{Account, call_as, register_account};

impl World {
    async fn dm(&self) -> (String, Account) {
        let bob = register_account(&self.store, "bob").await;
        let uri = format!("/dms/{}", bob.id);
        let (status, body) = call_as(&self.router, "POST", &uri, &self.computer(), None).await;
        assert!(status.is_success(), "{status} {body}");
        (body["channel_id"].as_str().unwrap().to_owned(), bob)
    }

    async fn group(&self) -> (String, Account, Account) {
        let bob = register_account(&self.store, "bob").await;
        let cat = register_account(&self.store, "cat").await;
        let body = json!({ "id": uuid::Uuid::now_v7().to_string(), "user_ids": [bob.id.to_string(), cat.id.to_string()] });
        let token = self.computer();
        let (status, body) = call_as(&self.router, "POST", "/dms/groups", &token, Some(body)).await;
        assert_eq!(status, StatusCode::CREATED, "{body}");
        (body["channel_id"].as_str().unwrap().to_owned(), bob, cat)
    }

    async fn rings(&self, channel: &str, token: &str) {
        let uri = format!("/channels/{channel}/voice/ring");
        let (status, body) = call_as(&self.router, "POST", &uri, token, None).await;
        assert_eq!(status, StatusCode::OK, "{body}");
    }

    async fn declines(&self, channel: &str, who: &Account) {
        let uri = format!("/channels/{channel}/voice/ring/decline");
        let (status, body) = call_as(&self.router, "POST", &uri, &who.token, None).await;
        assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
    }

    fn ring_ages(&self, channel: &str, by: Duration) {
        let channel = slimm_server::ids::ChannelId(channel.parse().unwrap());
        self.state.voice.rings().age_for_test(channel, by);
    }

    async fn ring_times_out(&self) {
        self.sweeps_rings_in(RING_TIMEOUT + Duration::from_secs(1))
            .await;
    }

    async fn sweeps_rings_in(&self, wait: Duration) {
        let state = &self.state;
        let later = Instant::now() + wait;
        sweep_stale_call_rings_at(&state.voice, &state.hub, &self.store, &state.push, later).await;
    }

    async fn calls(&self, channel: &str) {
        self.joins(channel, &self.computer()).await;
        self.rings(channel, &self.computer()).await;
    }

    async fn is_told_the_call_ended(&self, channel: &str, token: &str) {
        let (status, body) = self.asks(channel, token, "?automatic=true").await;
        assert_eq!(status, StatusCode::CONFLICT, "{body}");
        assert_eq!(body["code"], "call_ended");
    }
}

#[tokio::test]
async fn a_declined_caller_is_not_brought_back() {
    let mut world = World::start().await;
    let (dm, bob) = world.dm().await;
    let computer = world.computer();
    world.calls(&dm).await;
    world.declines(&dm, &bob).await;

    world.is_told_the_call_ended(&dm, &computer).await;
    world.is_told_the_call_ended(&dm, &world.phone).await;
    world.restart();
    world.is_told_the_call_ended(&dm, &computer).await;
}

#[tokio::test]
async fn an_unanswered_caller_is_not_brought_back() {
    let world = World::start().await;
    let (dm, _bob) = world.dm().await;
    world.calls(&dm).await;
    world.ring_times_out().await;

    world.is_told_the_call_ended(&dm, &world.computer()).await;
}

/// The goodbye of the app that leaves as it hears of the end changes nothing.
#[tokio::test]
async fn the_goodbye_after_the_end_keeps_the_answer() {
    let world = World::start().await;
    let (dm, _bob) = world.dm().await;
    world.calls(&dm).await;
    world.ring_times_out().await;
    world.hangs_up(&dm, &world.computer()).await;

    world.is_told_the_call_ended(&dm, &world.computer()).await;
}

/// A caller who blocked everyone else in a group has nobody to ring.
#[tokio::test]
async fn a_ring_that_ends_at_once_is_on_record() {
    let world = World::start().await;
    let (group, bob, cat) = world.group().await;
    let computer = world.computer();
    for other in [bob, cat] {
        let block = format!("/blocks/{}", other.id);
        let (status, body) = call_as(&world.router, "POST", &block, &computer, None).await;
        assert!(status.is_success(), "{status} {body}");
    }
    world.calls(&group).await;

    world.is_told_the_call_ended(&group, &computer).await;
}

#[tokio::test]
async fn a_caller_walking_back_in_on_their_token_is_taken_out() {
    let world = World::start().await;
    let (dm, bob) = world.dm().await;
    let computer = world.computer();
    let (_, minted) = world.asks(&dm, &computer, "").await;
    world.beats(&dm, &computer).await;
    world.rings(&dm, &computer).await;
    world.declines(&dm, &bob).await;
    world.recorder.removed.lock().unwrap().clear();

    world.sfu_lets_in(&dm, &minted, "PA_2").await;
    world.beats(&dm, &computer).await;

    world.is_taken_out(&dm).await;
}

#[tokio::test]
async fn a_fresh_press_after_the_end_works_at_once() {
    let world = World::start().await;
    let (dm, bob) = world.dm().await;
    let computer = world.computer();
    world.calls(&dm).await;
    world.declines(&dm, &bob).await;
    world.recorder.removed.lock().unwrap().clear();

    world.calls(&dm).await;

    world.is_left_in(&dm).await;
    world.comes_back(&dm, &computer).await;
}

/// Pressed while the server was out of reach, before the old ring ran out: still a press.
#[tokio::test]
async fn a_held_up_press_is_not_refused_by_the_end_of_a_ring() {
    let world = World::start().await;
    let (dm, _bob) = world.dm().await;
    let computer = world.computer();
    world.calls(&dm).await;
    world.ring_times_out().await;

    let (status, body) = world.asks(&dm, &computer, "?waited_ms=60000").await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

#[tokio::test]
async fn an_end_stamped_before_a_later_press_leaves_it_alone() {
    let world = World::start().await;
    let (dm, _bob) = world.dm().await;
    let computer = world.computer();
    let before = now_ms() - 1;
    world.joins(&dm, &computer).await;
    let channel = slimm_server::ids::ChannelId(dm.parse().unwrap());
    world
        .store
        .end_call_for(world.me(), channel, before)
        .await
        .unwrap();

    world.comes_back(&dm, &computer).await;
}

#[tokio::test]
async fn a_group_call_goes_on_after_one_declines() {
    let world = World::start().await;
    let (group, bob, cat) = world.group().await;
    let computer = world.computer();
    world.calls(&group).await;
    world.declines(&group, &bob).await;

    world.comes_back(&group, &computer).await;
    world.joins(&group, &cat.token).await;
    world.comes_back(&group, &computer).await;
}

/// Bob was not asked to answer (already declined) but joined; the last decline ends no live call.
#[tokio::test]
async fn the_last_decline_leaves_a_live_group_call_alone() {
    let world = World::start().await;
    let (group, bob, cat) = world.group().await;
    let computer = world.computer();
    world.calls(&group).await;
    world.declines(&group, &bob).await;
    world.joins(&group, &bob.token).await;
    world.declines(&group, &cat).await;

    world.comes_back(&group, &computer).await;
}

/// Answered in the last second: Bob's app is still connecting when the ring would run out.
#[tokio::test]
async fn an_answer_still_connecting_holds_the_ring_open() {
    let world = World::start().await;
    let (dm, bob) = world.dm().await;
    let computer = world.computer();
    world.calls(&dm).await;
    world.ring_ages(&dm, RING_TIMEOUT - Duration::from_secs(1));
    world.press(&dm, &bob.token).await;
    world.sweeps_rings_in(Duration::from_secs(5)).await;

    world.beats(&dm, &bob.token).await;
    world.comes_back(&dm, &computer).await;
}

/// An outage longer than any ring, in a call that was answered: both come back by themselves.
#[tokio::test]
async fn an_answered_call_outlives_its_ring_and_a_restart() {
    let mut world = World::start().await;
    let (dm, bob) = world.dm().await;
    let computer = world.computer();
    world.calls(&dm).await;
    world.joins(&dm, &bob.token).await;
    world.declines(&dm, &bob).await;
    world.ring_times_out().await;
    world.restart();

    world.comes_back(&dm, &computer).await;
    world.comes_back(&dm, &bob.token).await;
}

/// Bob pressed Answer but his app never got in: the ring still ends.
#[tokio::test]
async fn an_answer_that_never_connects_does_not_hold_the_ring_forever() {
    let world = World::start().await;
    let (dm, bob) = world.dm().await;
    world.calls(&dm).await;
    world.press(&dm, &bob.token).await;
    world.ring_times_out().await;

    world.is_told_the_call_ended(&dm, &world.computer()).await;
}

#[tokio::test]
async fn a_bot_gets_no_record() {
    let world = World::start().await;
    let bot = world
        .store
        .create_bot(
            "dj",
            "DJ",
            slimm_server::permissions::Permissions::NONE,
            world.me(),
        )
        .await
        .unwrap();
    let channel = slimm_server::ids::ChannelId(world.lounge.parse().unwrap());
    world
        .store
        .end_call_for(bot.bot.user_id, channel, now_ms())
        .await
        .unwrap();

    assert_eq!(
        world.store.call_choice(bot.bot.user_id).await.unwrap(),
        None
    );
}

fn now_ms() -> i64 {
    let since = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH);
    since.unwrap().as_millis() as i64
}
