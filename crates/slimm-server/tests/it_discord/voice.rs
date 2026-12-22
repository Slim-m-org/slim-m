// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who is in a call, and what a bot may do to them there.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::ids::UserId;
use slimm_server::permissions::Permissions;
use slimm_server::voice::{RoomLiveState, VoiceService};
use tower::ServiceExt;

use super::member_edit::MODERATOR;
use super::socket::{EVERYTHING, Live, listen};
use super::support::app::TestApp;
use super::support::fake_sfu::{RecordingRoomService, spawn_sfu};
use super::support::livekit_webhook::webhook_request;
use super::world::{PLAIN, World, number};

const KEY: &str = "key";
const SECRET: &str = "a-secret-at-least-32-chars-long!";
const VOICE_STATES: u64 = 1 << 7;
const IN_CALLS: i64 = MODERATOR
    | Permissions::CONNECT.bits()
    | Permissions::SPEAK.bits()
    | Permissions::MOVE_MEMBERS.bits();

/// A server with two calls, whose media server only writes down what it is told.
struct Call {
    world: World,
    sfu: RecordingRoomService,
    live: RoomLiveState,
    lounge: String,
    games: String,
}

impl Call {
    async fn start(name: &str, permissions: i64) -> Self {
        let sfu = RecordingRoomService::default();
        let voice = VoiceService::for_test(&spawn_sfu(sfu.clone()).await, KEY, SECRET);
        let live = voice.live_state();
        let app = TestApp::start_with(&format!("discord-{name}"), |state| state.voice(voice)).await;
        let world = World::in_app(app, permissions).await;
        let mut channels = Vec::new();
        for name in ["lounge", "games"] {
            let body = json!({"name": name, "kind": "voice"});
            let admin = &world.app.admin.token;
            let made = world.native(admin, "POST", "/channels", body).await;
            channels.push(made["id"].as_str().unwrap().to_owned());
        }
        let [lounge, games] = channels.try_into().unwrap();
        Self {
            world,
            sfu,
            live,
            lounge,
            games,
        }
    }

    /// The media server says that `user` joined or left the lounge.
    async fn report(&self, event: &str, user: UserId) {
        let room = format!("channel-{}", self.lounge);
        self.sfu.seat_in(&room, &[user]);
        let body = json!({
            "event": event,
            "room": {"name": room},
            "participant": {"identity": user.to_string(), "sid": format!("PA_{user}")},
        });
        let router = self.world.app.router.clone();
        let done = router.oneshot(webhook_request(body, KEY, SECRET)).await;
        assert_eq!(done.unwrap().status(), StatusCode::NO_CONTENT);
    }

    async fn member_joins(&self) {
        self.report("participant_joined", self.world.app.member.id)
            .await;
    }

    fn state_path(&self) -> String {
        let world = &self.world;
        format!(
            "/guilds/{}/voice-states/{}",
            world.guild,
            world.member_number()
        )
    }
}

#[tokio::test]
async fn a_bot_reads_who_is_in_a_call() {
    let call = Call::start("voice-read", PLAIN).await;
    let world = &call.world;
    let path = call.state_path();
    world.refused(("GET", &path), Value::Null, 404, 10065).await;
    let own = format!("/guilds/{}/voice-states/@me", world.guild);
    world.refused(("GET", &own), Value::Null, 404, 10065).await;

    call.member_joins().await;
    let state = world.get(&path).await;
    assert_eq!(state["channel_id"], json!(number(&call.lounge)));
    assert_eq!(state["user_id"], json!(world.member_number()));
    assert_eq!(
        (&state["mute"], &state["deaf"]),
        (&json!(false), &json!(false))
    );

    let mut live = Live::open(listen(world).await, "").await;
    live.identify(&world.bot, EVERYTHING | VOICE_STATES).await;
    let guild = live.next("GUILD_CREATE").await;
    assert_eq!(guild["voice_states"][0]["user_id"], state["user_id"]);
    assert_eq!(guild["voice_states"][0].get("guild_id"), None);
}

#[tokio::test]
async fn somebody_who_hides_is_in_no_call_a_bot_can_see() {
    let call = Call::start("voice-hidden", PLAIN).await;
    call.member_joins().await;
    let world = &call.world;
    let hide = json!({"visibility": "hidden"});
    let member = &world.app.member.token;
    world.native(member, "PATCH", "/presence", hide).await;
    let path = call.state_path();
    world.refused(("GET", &path), Value::Null, 404, 10065).await;
}

#[tokio::test]
async fn a_bot_mutes_and_unmutes_somebody_in_a_call() {
    let call = Call::start("voice-mute", IN_CALLS).await;
    let world = &call.world;
    let member = world.member_path();
    let muted = json!({"mute": true});
    world
        .refused(("PATCH", &member), muted.clone(), 400, 40032)
        .await;

    call.member_joins().await;
    let mut live = Live::start(world, EVERYTHING | VOICE_STATES).await;
    let edited = world.call_because(("PATCH", &member), muted, "Loud").await;
    assert_eq!(
        (&edited.body["mute"], &edited.body["deaf"]),
        (&json!(true), &json!(false))
    );
    assert_eq!(live.next("GUILD_MEMBER_UPDATE").await["mute"], true);
    let told = live.next("VOICE_STATE_UPDATE").await;
    assert_eq!(
        (&told["mute"], &told["self_mute"]),
        (&json!(true), &json!(true))
    );
    let entry = &world.moderation_log().await[0];
    assert_eq!(entry["action"], "voice_silence");
    assert_eq!(entry["reason"], "muted: Loud");

    let edited = world.ok("PATCH", &member, json!({"deaf": true})).await;
    assert_eq!(
        (&edited["mute"], &edited["deaf"]),
        (&json!(true), &json!(true))
    );
    let lifted = json!({"mute": false, "deaf": false});
    let edited = world.ok("PATCH", &member, lifted).await;
    assert_eq!(
        (&edited["mute"], &edited["deaf"]),
        (&json!(false), &json!(false))
    );
}

#[tokio::test]
async fn a_bot_moves_somebody_and_puts_them_out() {
    let call = Call::start("voice-move", IN_CALLS).await;
    let world = &call.world;
    let member = world.member_path();
    call.member_joins().await;
    let to = json!({"channel_id": number(&call.games)});
    world.ok("PATCH", &member, to).await;
    let removed = call.sfu.removed.lock().unwrap().clone();
    assert_eq!(
        removed[0]["room"],
        json!(format!("channel-{}", call.lounge))
    );

    call.sfu.removed.lock().unwrap().clear();
    call.live.mark_left(
        call.lounge
            .parse()
            .map(slimm_server::ids::ChannelId)
            .unwrap(),
        world.app.member.id,
        &format!("PA_{}", world.app.member.id),
    );
    let who = world.app.member.id;
    let lounge = call.lounge.parse().map(slimm_server::ids::ChannelId);
    call.live
        .mark_joined(lounge.unwrap(), who, "PA_again", None);
    world
        .ok("PATCH", &member, json!({"channel_id": null}))
        .await;
    assert!(!call.sfu.removed.lock().unwrap().is_empty());
}

#[tokio::test]
async fn a_bot_without_the_rights_changes_nothing_in_a_call() {
    let call = Call::start("voice-plain", PLAIN).await;
    let world = &call.world;
    call.member_joins().await;
    let member = world.member_path();
    let wishes = [
        json!({"mute": true}),
        json!({"deaf": true}),
        json!({"channel_id": null}),
        json!({"channel_id": number(&call.games)}),
    ];
    for wish in wishes {
        world.refused(("PATCH", &member), wish, 403, 50013).await;
    }
    assert!(call.sfu.removed.lock().unwrap().is_empty());
}
