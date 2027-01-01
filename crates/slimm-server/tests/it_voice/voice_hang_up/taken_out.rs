// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every other way somebody is taken out of a call: once the reason is over, no app of theirs
//! walks back in by itself, and their own Join works.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::http::evict_who_lost_access;
use slimm_server::permissions::Permissions;
use tower::ServiceExt;

use super::{SFU_KEY, SFU_SECRET, World};
use crate::support::app::{Account, call_as, register_account};
use crate::support::livekit_webhook::webhook_request;
use crate::support::wait::wait_until;

impl World {
    async fn member(&self, name: &str) -> Account {
        register_account(&self.store, name).await
    }

    async fn does(&self, who: &Account, (method, uri): (&str, &str), body: Option<Value>) {
        let (status, answer) = call_as(&self.router, method, uri, &who.token, body).await;
        assert!(status.is_success(), "{method} {uri}: {status} {answer}");
    }

    /// The SFU reports a join of `who` that this server was never asked about.
    async fn lets_in(&self, channel: &str, who: &Account) {
        let body = json!({
            "event": "participant_joined",
            "room": { "name": format!("channel-{channel}") },
            "participant": { "identity": who.id.to_string(), "sid": "PA_2" },
        });
        let request = webhook_request(body, SFU_KEY, SFU_SECRET);
        let response = self.router.clone().oneshot(request).await.unwrap();
        assert_eq!(response.status(), StatusCode::NO_CONTENT);
    }

    async fn only_comes_back_by_a_press(&self, channel: &str, who: &Account) {
        let (status, body) = self.asks(channel, &who.token, "?automatic=true").await;
        assert_eq!(status, StatusCode::CONFLICT, "{body}");
        assert_eq!(body["code"], "removed_from_call");
        self.joins(channel, &who.token).await;
        self.comes_back(channel, &who.token).await;
    }
}

#[tokio::test]
async fn a_timeout_that_is_over_brings_nobody_back() {
    let world = World::start().await;
    let ann = world.member("ann").await;
    world.joins(&world.lounge, &ann.token).await;
    let uri = format!("/members/{}/timeout", ann.id);
    let body = json!({ "duration_seconds": 600 });
    world.does(&world.admin, ("PUT", &uri), Some(body)).await;
    world.does(&world.admin, ("DELETE", &uri), None).await;

    world.only_comes_back_by_a_press(&world.lounge, &ann).await;
}

#[tokio::test]
async fn access_that_is_given_back_brings_nobody_back() {
    let world = World::start().await;
    let ann = world.member("ann").await;
    world.joins(&world.lounge, &ann.token).await;
    let uri = format!("/channels/{}/overwrites/member/{}", world.lounge, ann.id);
    let shut = json!({ "allow": 0, "deny": Permissions::CONNECT.bits() });
    world.does(&world.admin, ("PUT", &uri), Some(shut)).await;
    evict_who_lost_access(&world.state).await;
    world.does(&world.admin, ("DELETE", &uri), None).await;

    world.only_comes_back_by_a_press(&world.lounge, &ann).await;
}

/// Their app was away as the access went, and came in on the token it held.
#[tokio::test]
async fn a_join_that_was_turned_away_is_not_made_again_by_the_app() {
    let mut world = World::start().await;
    let ann = world.member("ann").await;
    world.joins(&world.lounge, &ann.token).await;
    world.restart();
    let uri = format!("/channels/{}/overwrites/member/{}", world.lounge, ann.id);
    let shut = json!({ "allow": 0, "deny": Permissions::CONNECT.bits() });
    world.does(&world.admin, ("PUT", &uri), Some(shut)).await;
    world.lets_in(&world.lounge, &ann).await;
    wait_until("the join to be turned away", || {
        !world.recorder.removed.lock().unwrap().is_empty()
    })
    .await;
    world.does(&world.admin, ("DELETE", &uri), None).await;

    world.only_comes_back_by_a_press(&world.lounge, &ann).await;
}

#[tokio::test]
async fn a_block_that_is_lifted_brings_nobody_back() {
    let world = World::start().await;
    let ann = world.member("ann").await;
    let dm = world.store.open_dm(world.me(), ann.id).await.unwrap();
    let dm = dm.id.to_string();
    world.joins(&dm, &ann.token).await;
    let uri = format!("/blocks/{}", ann.id);
    world.does(&world.admin, ("POST", &uri), None).await;
    world.does(&world.admin, ("DELETE", &uri), None).await;

    world.only_comes_back_by_a_press(&dm, &ann).await;
}

#[tokio::test]
async fn somebody_brought_back_into_a_group_is_not_put_on_its_call() {
    let world = World::start().await;
    let ann = world.member("ann").await;
    let ben = world.member("ben").await;
    let body =
        json!({ "id": uuid::Uuid::now_v7(), "user_ids": [ann.id.to_string(), ben.id.to_string()] });
    let admin = &world.admin.token;
    let (status, made) = call_as(&world.router, "POST", "/dms/groups", admin, Some(body)).await;
    assert!(status.is_success(), "{status} {made}");
    let group = made["channel_id"].as_str().unwrap();
    world.joins(group, &ann.token).await;
    let leave = format!("/dms/groups/{group}/leave");
    world.does(&ann, ("POST", &leave), None).await;
    let members = format!("/dms/groups/{group}/members");
    let body = json!({ "user_id": ann.id.to_string() });
    world
        .does(&world.admin, ("POST", &members), Some(body))
        .await;

    world.only_comes_back_by_a_press(group, &ann).await;
}

/// A bot is a program that is told to join, and nothing it asks for counts as a press.
#[tokio::test]
async fn an_ejected_bot_may_be_sent_to_a_call_again() {
    let world = World::start().await;
    let body = json!({ "username": "jukebox" });
    let admin = &world.admin.token;
    let (_, made) = call_as(&world.router, "POST", "/bots", admin, Some(body)).await;
    let id = made["bot"]["user_id"].as_str().unwrap();
    let bot = Account {
        id: slimm_server::ids::UserId(id.parse().unwrap()),
        token: made["token"].as_str().unwrap().to_owned(),
    };
    world.joins(&world.lounge, &bot.token).await;
    let uri = format!("/channels/{}/voice/participants/{id}/kick", world.lounge);
    world.does(&world.admin, ("POST", &uri), None).await;
    world.recorder.removed.lock().unwrap().clear();

    world.joins(&world.den, &bot.token).await;
    world.joins(&world.lounge, &bot.token).await;

    tokio::time::sleep(std::time::Duration::from_millis(300)).await;
    let removed = world.recorder.removed.lock().unwrap();
    assert!(
        removed.is_empty(),
        "the bot was taken out again: {removed:?}"
    );
}
