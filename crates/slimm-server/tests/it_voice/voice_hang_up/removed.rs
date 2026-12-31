// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Somebody a moderator took out of a call: only their own Join brings them back.

use super::World;
use crate::support::app::call_as;
use axum::http::StatusCode;

impl World {
    async fn is_ejected(&self, channel: &str) {
        let uri = format!("/channels/{channel}/voice/participants/{}/kick", self.me());
        let (status, body) = call_as(&self.router, "POST", &uri, &self.computer(), None).await;
        assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
    }

    async fn is_told_of_the_removal(&self, channel: &str, token: &str) {
        let (status, body) = self.asks(channel, token, "?automatic=true").await;
        assert_eq!(status, StatusCode::CONFLICT, "{body}");
        assert_eq!(body["code"], "removed_from_call");
    }
}

/// Their network was down as they were ejected, so the app never heard of it.
#[tokio::test]
async fn an_ejected_person_is_not_brought_back_by_their_app() {
    let mut world = World::start().await;
    let (computer, phone) = (world.computer(), world.phone.clone());
    world.joins(&world.lounge, &computer).await;
    world.is_ejected(&world.lounge).await;

    world.is_told_of_the_removal(&world.lounge, &computer).await;
    world.is_told_of_the_removal(&world.lounge, &phone).await;
    world.restart();
    world.is_told_of_the_removal(&world.lounge, &computer).await;
}

/// Apps from before the question was asked go straight back in on the token they hold.
#[tokio::test]
async fn an_app_that_walks_back_in_after_an_ejection_is_taken_out_at_its_first_sign_of_life() {
    let world = World::start().await;
    let computer = world.computer();
    let (_, minted) = world.asks(&world.lounge, &computer, "").await;
    world.beats(&world.lounge, &computer).await;
    world.is_ejected(&world.lounge).await;
    world.recorder.removed.lock().unwrap().clear();

    world.sfu_lets_in(&world.lounge, &minted, "PA_2").await;
    world.beats(&world.lounge, &computer).await;

    world.is_taken_out(&world.lounge).await;
}

#[tokio::test]
async fn an_ejection_from_a_call_with_nothing_on_record_is_remembered() {
    let world = World::start().await;
    let computer = world.computer();
    let (_, minted) = world.asks(&world.lounge, &computer, "").await;
    world.beats(&world.lounge, &computer).await;
    world.forgets_every_choice().await;
    world.is_ejected(&world.lounge).await;

    world.sfu_lists(&world.lounge, &minted, "PA_2");
    world.is_told_of_the_removal(&world.lounge, &computer).await;
}

#[tokio::test]
async fn an_ejected_person_who_presses_join_is_back() {
    let world = World::start().await;
    let computer = world.computer();
    world.joins(&world.lounge, &computer).await;
    world.is_ejected(&world.lounge).await;
    world.recorder.removed.lock().unwrap().clear();

    world.joins(&world.lounge, &computer).await;

    world.is_left_in(&world.lounge).await;
    world.comes_back(&world.lounge, &computer).await;
}

/// The press that started another call came first: a late ejection from the old one ends nothing.
#[tokio::test]
async fn an_ejection_from_the_old_call_leaves_the_new_one_alone() {
    let world = World::start().await;
    let computer = world.computer();
    world.joins(&world.lounge, &computer).await;
    world.joins(&world.den, &computer).await;
    world.is_ejected(&world.lounge).await;

    world.comes_back(&world.den, &computer).await;
}

/// The app that is put out says goodbye like any other, which is not its person's own hang-up.
#[tokio::test]
async fn the_goodbye_of_an_ejected_app_does_not_hide_the_ejection() {
    let world = World::start().await;
    let computer = world.computer();
    world.joins(&world.lounge, &computer).await;
    world.is_ejected(&world.lounge).await;
    world.hangs_up(&world.lounge, &computer).await;

    world.is_told_of_the_removal(&world.lounge, &computer).await;
}
