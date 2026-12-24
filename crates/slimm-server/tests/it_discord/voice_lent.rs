// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot moves somebody into a call they may not connect to: for that one stay and no longer.

use std::time::Duration;

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use super::voice::{Call, IN_CALLS};
use super::world::number;

const VIEW: Permissions = Permissions::VIEW_CHANNEL;
const CONNECT: Permissions = Permissions::CONNECT;
const BARRED: &str = "that person cannot join that channel";

impl Call {
    /// Takes `right` in `channel` from one person.
    async fn bar(&self, channel: &str, person: &str, right: Permissions) {
        let path = format!("/channels/{channel}/overwrites/member/{person}");
        let body = json!({"allow": 0, "deny": right.bits()});
        self.as_admin("PUT", &path, body).await;
    }

    async fn as_admin(&self, method: &str, path: &str, body: Value) {
        let app = &self.world.app;
        let done = app.call(method, path, &app.admin.token, Some(body)).await;
        assert!(done.0.is_success(), "{path} {done:?}");
    }

    async fn time_out(&self) {
        let path = format!("/members/{}/timeout", self.world.app.member.id);
        let body = json!({"duration_seconds": 3600, "reason": "quiet"});
        self.as_admin("PUT", &path, body).await;
    }

    /// The answer to the member's own app: its status.
    async fn member_asks(&self, method: &str, channel: &str, what: &str) -> u16 {
        let app = &self.world.app;
        let path = format!("/channels/{channel}/voice/{what}");
        let done = app.call(method, &path, &app.member.token, None).await;
        done.0.as_u16()
    }

    async fn member_enters(&self, channel: &str) -> u16 {
        self.member_asks("POST", channel, "token").await
    }

    async fn member_beats(&self, channel: &str) -> u16 {
        self.member_asks("POST", channel, "heartbeat").await
    }

    async fn games(&self, event: &str, sid: &str) {
        let member = self.world.app.member.id;
        self.report_in(&self.games, event, (member, sid)).await;
    }

    async fn bot_moves(&self) {
        let to = json!({"channel_id": number(&self.games)});
        let world = &self.world;
        world.ok("PATCH", &world.member_path(), to).await;
    }

    async fn bot_may_not_move(&self, why: &str) {
        let to = json!({"channel_id": number(&self.games)});
        let world = &self.world;
        let at = world.member_path();
        let said = world.refused(("PATCH", &at), to, 400, 50035).await;
        assert!(said.to_string().contains(why), "{said}");
        assert_eq!(self.member_enters(&self.games).await, 403);
    }

    /// Whether the member is put out of the games within a moment.
    async fn is_put_out(&self) -> bool {
        let room = json!(format!("channel-{}", self.games));
        for _ in 0..40 {
            let removed = self.sfu.removed.lock().unwrap().clone();
            if removed.iter().any(|one| one["room"] == room) {
                return true;
            }
            tokio::time::sleep(Duration::from_millis(25)).await;
        }
        false
    }
}

/// The member is in the lounge and may see the games, but not connect to them.
async fn barred(name: &str) -> Call {
    let call = Call::start(name, IN_CALLS).await;
    call.member_joins().await;
    let member = call.world.app.member.id.to_string();
    call.bar(&call.games, &member, CONNECT).await;
    call
}

/// The same, after the bot moved them and their app followed.
async fn inside(name: &str) -> Call {
    let call = barred(name).await;
    call.bot_moves().await;
    assert_eq!(call.member_enters(&call.games).await, 200);
    call.games("participant_joined", "PA_1").await;
    assert_eq!(call.member_beats(&call.games).await, 204);
    call
}

#[tokio::test]
async fn somebody_moved_where_they_may_not_connect_comes_in_and_stays() {
    let call = barred("lent-in").await;
    assert_eq!(call.member_enters(&call.games).await, 403);
    call.bot_moves().await;
    assert_eq!(call.member_enters(&call.games).await, 200);
    call.games("participant_joined", "PA_1").await;
    assert_eq!(call.member_beats(&call.games).await, 204);
    assert!(!call.is_put_out().await);
    assert_eq!(call.member_beats(&call.games).await, 204);
}

#[tokio::test]
async fn whoever_leaves_does_not_come_back_in() {
    let call = inside("lent-back").await;
    call.games("participant_left", "PA_1").await;
    assert_eq!(call.member_enters(&call.games).await, 403);
    assert_eq!(call.member_beats(&call.games).await, 403);
    call.sfu.removed.lock().unwrap().clear();
    // A token the media server renewed still opens the room, and is no way around it.
    call.games("participant_joined", "PA_2").await;
    assert!(call.is_put_out().await);
}

#[tokio::test]
async fn a_second_connection_is_not_let_in_beside_the_first() {
    let call = inside("lent-twice").await;
    assert_eq!(call.member_enters(&call.games).await, 403);
    call.games("participant_joined", "PA_2").await;
    assert!(call.is_put_out().await);
}

#[tokio::test]
async fn the_move_opens_no_other_channel_and_nobody_else() {
    let call = barred("lent-other").await;
    let admin = &call.world.app.admin.token;
    let body = json!({"name": "third", "kind": "voice"});
    let third = call.world.native(admin, "POST", "/channels", body).await;
    let third = third["id"].as_str().unwrap();
    let member = call.world.app.member.id.to_string();
    call.bar(third, &member, CONNECT).await;
    call.bot_moves().await;
    assert_eq!(call.member_enters(third).await, 403);
}

#[tokio::test]
async fn who_may_not_see_the_channel_is_not_moved() {
    let call = barred("lent-unseen").await;
    let member = call.world.app.member.id.to_string();
    call.bar(&call.games, &member, VIEW.union(CONNECT)).await;
    call.bot_may_not_move(BARRED).await;
}

#[tokio::test]
async fn a_bot_lends_no_connect_that_it_does_not_have() {
    let call = barred("lent-bot").await;
    call.bar(&call.games, &call.world.bot_uuid, CONNECT).await;
    call.bot_may_not_move(BARRED).await;
}

#[tokio::test]
async fn who_is_timed_out_is_not_moved_in_and_does_not_stay() {
    let call = barred("lent-timeout").await;
    call.time_out().await;
    call.bot_may_not_move(BARRED).await;

    let call = barred("lent-timeout-way").await;
    call.bot_moves().await;
    call.time_out().await;
    assert_eq!(call.member_enters(&call.games).await, 403);

    let call = inside("lent-timeout-in").await;
    call.time_out().await;
    assert_eq!(call.member_beats(&call.games).await, 403);
    assert!(call.is_put_out().await);
}

#[tokio::test]
async fn who_is_banned_on_the_way_is_put_out() {
    let call = barred("lent-ban").await;
    call.bot_moves().await;
    let path = format!("/members/{}/removal", call.world.app.member.id);
    call.as_admin("PUT", &path, json!({"reason": "out"})).await;
    assert_ne!(call.member_enters(&call.games).await, 200);
    call.games("participant_joined", "PA_1").await;
    assert!(call.is_put_out().await);
}

#[tokio::test]
async fn a_full_call_stays_full() {
    let call = barred("lent-full").await;
    let games = format!("/channels/{}", call.games);
    call.as_admin("PATCH", &games, json!({"user_limit": 1}))
        .await;
    let room = format!("channel-{}", call.games);
    call.sfu.seat_in(&room, &[call.world.app.admin.id]);
    call.bot_may_not_move("that call is full").await;
}

#[tokio::test]
async fn a_person_moves_nobody_where_they_may_not_connect() {
    let call = barred("lent-native").await;
    let app = &call.world.app;
    let path = format!(
        "/channels/{}/voice/participants/{}/move",
        call.lounge, app.member.id
    );
    let to = json!({"to_channel_id": call.games});
    let done = app.call("POST", &path, &app.admin.token, Some(to)).await;
    assert_eq!(done.0.as_u16(), 409, "{done:?}");
    assert_eq!(call.member_enters(&call.games).await, 403);
}
