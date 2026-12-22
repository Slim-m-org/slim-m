// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! "hey space, pause stream" and "play stream" press the play/pause control of
//! the bot whose watch session the call is synced to, through the same route
//! and permission check as the call dock's button, and only when the stream is
//! in the state the command changes. See docs/decisions/0113-call-transcripts.md.

use std::time::Duration;

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::ids::UserId;
use slimm_server::permissions::Permissions;
use slimm_server::store::TranscriptionMode;

use crate::support;
use support::call_audio_world::{Person, Rig};
use support::wait::wait_for;
use support::ws::{Client, connect, serve, wait_for_frame};

/// The runtime re-reads the switch on its 5 s standing check.
const REFRESH: Duration = Duration::from_millis(5_500);
const HEARD: Duration = Duration::from_secs(4);
const SILENCE: Duration = Duration::from_millis(1_500);

struct Bot {
    id: UserId,
    who: Person,
    ws: Client,
}

struct Scene {
    rig: Rig,
    addr: std::net::SocketAddr,
}

fn controls(permission: Option<i64>) -> Value {
    let mut pause = json!({ "id": "jf-playpause", "label": "Pause", "icon": "pause" });
    if let Some(bit) = permission {
        pause["permission"] = json!(bit);
    }
    json!({ "call_controls": [
        pause,
        { "id": "jf-stop", "label": "Stop", "icon": "stop" },
    ] })
}

fn film(playing: bool) -> Value {
    json!({ "item_id": "item-1", "title": "A Film", "duration_ms": 5_400_000,
            "playing": playing, "position_ms": 1_000 })
}

/// A transcribed call with spoken commands on and `people` members besides the owner, all on the call.
async fn scene(name: &str, people: usize) -> Scene {
    let rig = Rig::start(name, people).await;
    rig.store
        .set_call_transcription(TranscriptionMode::Always)
        .await
        .unwrap();
    let body = json!({ "voice_commands": true });
    let (status, _) = rig
        .call(&rig.admin, "PATCH", "/space/settings", Some(body))
        .await;
    assert_eq!(status, StatusCode::OK);
    tokio::time::sleep(REFRESH).await;
    let addr = serve(rig.state.clone()).await;
    Scene { rig, addr }
}

impl Scene {
    async fn bot(&self, name: &str, ui: Value) -> Bot {
        let made = self
            .rig
            .store
            .create_bot(name, name, Permissions::NONE, self.rig.admin.id)
            .await
            .unwrap();
        let who = Person {
            id: made.bot.user_id,
            token: made.token,
        };
        let (status, _) = self.rig.call(&who, "PUT", "/bots/ui", Some(ui)).await;
        assert_eq!(status, StatusCode::NO_CONTENT);
        self.rig
            .state
            .voice
            .record_heartbeat_reporting_new(who.id, self.rig.channel);
        let (_, minted) = self
            .rig
            .call(&who, "POST", "/auth/ws-ticket", Some(json!({})))
            .await;
        let ws = connect(self.addr, minted["ticket"].as_str().unwrap()).await;
        Bot {
            id: who.id,
            who,
            ws,
        }
    }

    async fn stream(&self, bot: &Bot, playing: bool) {
        let uri = format!("/channels/{}/watch-session", self.rig.channel);
        let (status, _) = self
            .rig
            .call(&bot.who, "PUT", &uri, Some(film(playing)))
            .await;
        assert_eq!(status, StatusCode::NO_CONTENT);
    }

    /// Puts `who` on the call and, for the first one, waits for the transcript to start.
    async fn on_the_call(&self, who: &Person) {
        self.rig
            .state
            .voice
            .record_heartbeat_reporting_new(who.id, self.rig.channel);
        self.rig.join(who).await;
        let rig = &self.rig;
        let id = who.id.to_string();
        wait_for("the speaker to be heard", || {
            let heard = rig
                .listener
                .include_sets()
                .last()
                .is_some_and(|s| s.contains(&id));
            async move { heard.then_some(()) }
        })
        .await;
    }

    fn says(&self, who: &Person, text: &str) {
        self.rig
            .listener
            .segment(&self.rig.session_id(), &who.id.to_string(), text);
    }
}

async fn press(bot: &mut Bot) -> Option<Value> {
    wait_for_frame(&mut bot.ws, "interaction.created", HEARD).await
}

async fn no_press(bot: &mut Bot) {
    let frame = wait_for_frame(&mut bot.ws, "interaction.created", SILENCE).await;
    assert!(
        frame.is_none(),
        "the bot should not have been pressed: {frame:?}"
    );
}

#[tokio::test]
async fn pause_stream_presses_the_bots_button_as_the_speaker() {
    let s = scene("spoken-stream-pause", 1).await;
    let mut jelly = s.bot("jelly", controls(None)).await;
    s.stream(&jelly, true).await;
    let who = &s.rig.people[0];
    s.on_the_call(who).await;

    s.says(who, "Hey space, pause the movie.");
    let frame = press(&mut jelly).await.expect("the bot hears the press");
    assert_eq!(frame["custom_id"], "jf-playpause");
    assert_eq!(frame["user_id"], who.id.to_string());
    assert_eq!(frame["channel_id"], s.rig.channel.to_string());
    assert_eq!(frame["kind"], "call_control");
    assert!(frame.get("option_id").is_none());
}

#[tokio::test]
async fn pause_acts_only_on_a_playing_stream_and_play_only_on_a_paused_one() {
    let s = scene("spoken-stream-explicit", 3).await;
    let mut jelly = s.bot("jelly", controls(None)).await;
    s.stream(&jelly, true).await;
    let [a, b, c] = [&s.rig.people[0], &s.rig.people[1], &s.rig.people[2]];
    for who in [a, b, c] {
        s.on_the_call(who).await;
    }

    s.says(a, "Hey space, play stream.");
    no_press(&mut jelly).await;

    s.stream(&jelly, false).await;
    s.says(b, "Hey space, pause stream.");
    no_press(&mut jelly).await;

    s.says(c, "Hey space, resume.");
    let frame = press(&mut jelly).await.expect("play on a paused stream");
    assert_eq!(frame["user_id"], c.id.to_string());
}

#[tokio::test]
async fn the_speaker_needs_the_permission_the_dock_button_needs() {
    let s = scene("spoken-stream-permission", 1).await;
    let gated = controls(Some(Permissions::MANAGE_MESSAGES.bits()));
    let mut jelly = s.bot("jelly", gated).await;
    s.stream(&jelly, true).await;
    let who = &s.rig.people[0];
    let owner = &s.rig.admin;
    s.on_the_call(who).await;
    s.on_the_call(owner).await;

    s.says(who, "Hey space, pause stream.");
    no_press(&mut jelly).await;

    s.says(owner, "Hey space, pause stream.");
    let frame = press(&mut jelly).await.expect("a holder of the permission");
    assert_eq!(frame["user_id"], owner.id.to_string());
}

#[tokio::test]
async fn no_stream_or_a_speaker_off_the_call_is_no_press() {
    let s = scene("spoken-stream-none", 2).await;
    let mut jelly = s.bot("jelly", controls(None)).await;
    let (a, b) = (&s.rig.people[0], &s.rig.people[1]);
    s.on_the_call(a).await;
    s.on_the_call(b).await;

    s.says(a, "Hey space, pause stream.");
    no_press(&mut jelly).await;

    s.stream(&jelly, true).await;
    assert!(
        s.rig
            .state
            .voice
            .forget_heartbeat_reporting_removed(b.id, s.rig.channel)
    );
    s.says(b, "Hey space, pause stream.");
    no_press(&mut jelly).await;
}

#[tokio::test]
async fn with_several_bots_only_the_one_holding_the_stream_is_pressed() {
    let s = scene("spoken-stream-bots", 1).await;
    let other = json!({ "call_controls": [
        { "id": "mp-playpause", "label": "Pause", "icon": "pause" },
    ] });
    let mut aardvark = s.bot("aardvark", other).await;
    let mut jelly = s.bot("jelly", controls(None)).await;
    s.stream(&jelly, true).await;
    let who = &s.rig.people[0];
    s.on_the_call(who).await;

    s.says(who, "Hey space, pause stream.");
    let frame = press(&mut jelly).await.expect("the bot holding the stream");
    assert_eq!(frame["custom_id"], "jf-playpause");
    assert_eq!(frame["user_id"], who.id.to_string());
    no_press(&mut aardvark).await;
}

#[tokio::test]
async fn two_play_pause_buttons_on_the_holder_are_ambiguous_and_press_nothing() {
    let s = scene("spoken-stream-two", 1).await;
    let two = json!({ "call_controls": [
        { "id": "a", "label": "Pause", "icon": "pause" },
        { "id": "b", "label": "Play", "icon": "play" },
    ] });
    let mut jelly = s.bot("jelly", two).await;
    s.stream(&jelly, true).await;
    let who = &s.rig.people[0];
    s.on_the_call(who).await;

    s.says(who, "Hey space, pause stream.");
    no_press(&mut jelly).await;
}

#[tokio::test]
async fn talk_that_only_mentions_pausing_presses_nothing() {
    let s = scene("spoken-stream-talk", 1).await;
    let mut jelly = s.bot("jelly", controls(None)).await;
    s.stream(&jelly, true).await;
    let who = &s.rig.people[0];
    s.on_the_call(who).await;

    s.says(who, "Can you pause the stream for a second?");
    s.says(who, "Hey space, pause for a moment.");
    no_press(&mut jelly).await;
}

#[tokio::test]
async fn two_speakers_saying_pause_before_the_bot_reports_press_once() {
    let s = scene("spoken-stream-twice", 2).await;
    let mut jelly = s.bot("jelly", controls(None)).await;
    s.stream(&jelly, true).await;
    let (a, b) = (&s.rig.people[0], &s.rig.people[1]);
    s.on_the_call(a).await;
    s.on_the_call(b).await;

    s.says(a, "Hey space, pause stream.");
    press(&mut jelly).await.expect("the first pause");
    s.says(b, "Hey space, pause stream.");
    no_press(&mut jelly).await;
}

#[tokio::test]
async fn a_dock_press_then_the_late_spoken_line_press_once() {
    let s = scene("spoken-stream-dock", 1).await;
    let mut jelly = s.bot("jelly", controls(None)).await;
    s.stream(&jelly, true).await;
    let who = &s.rig.people[0];
    s.on_the_call(who).await;

    let uri = format!(
        "/channels/{}/bot-ui/{}/interactions",
        s.rig.channel, jelly.id
    );
    let body = json!({ "id": uuid::Uuid::now_v7().to_string(), "surface": "call_control",
                       "entry_id": "jf-playpause" });
    let (status, _) = s.rig.call(who, "POST", &uri, Some(body)).await;
    assert_eq!(status, StatusCode::OK);
    press(&mut jelly).await.expect("the dock press");

    s.says(who, "Hey space, pause stream.");
    no_press(&mut jelly).await;
}

#[tokio::test]
async fn a_play_after_the_bot_reported_its_pause_still_works() {
    let s = scene("spoken-stream-report", 2).await;
    let mut jelly = s.bot("jelly", controls(None)).await;
    s.stream(&jelly, true).await;
    let (a, b) = (&s.rig.people[0], &s.rig.people[1]);
    s.on_the_call(a).await;
    s.on_the_call(b).await;

    s.says(a, "Hey space, pause stream.");
    press(&mut jelly).await.expect("the pause");
    tokio::time::sleep(Duration::from_millis(20)).await;
    s.stream(&jelly, false).await;
    s.says(b, "Hey space, play stream.");
    let frame = press(&mut jelly).await.expect("a genuine play");
    assert_eq!(frame["user_id"], b.id.to_string());
}

#[tokio::test]
async fn a_member_who_is_timed_out_is_refused_as_on_the_dock() {
    let s = scene("spoken-stream-timeout", 1).await;
    let mut jelly = s.bot("jelly", controls(None)).await;
    s.stream(&jelly, true).await;
    let who = &s.rig.people[0];
    s.on_the_call(who).await;
    s.rig
        .store
        .set_member_timeout(who.id, i64::MAX, None, s.rig.admin.id)
        .await
        .unwrap();

    s.says(who, "Hey space, pause stream.");
    no_press(&mut jelly).await;
}

#[tokio::test]
async fn a_control_the_player_hides_is_not_pressed() {
    let s = scene("spoken-stream-hidden", 1).await;
    let mut jelly = s.bot("jelly", controls(None)).await;
    let uri = format!("/channels/{}/watch-session", s.rig.channel);
    let mut film = film(true);
    film["player"] = json!({ "hidden_control_ids": ["jf-playpause"] });
    let (status, body) = s.rig.call(&jelly.who, "PUT", &uri, Some(film)).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
    let who = &s.rig.people[0];
    s.on_the_call(who).await;

    s.says(who, "Hey space, pause stream.");
    no_press(&mut jelly).await;
}

#[tokio::test]
async fn a_bot_that_is_not_connected_is_not_pressed() {
    let s = scene("spoken-stream-offline", 1).await;
    let mut jelly = s.bot("jelly", controls(None)).await;
    s.stream(&jelly, true).await;
    let who = &s.rig.people[0];
    s.on_the_call(who).await;
    jelly.ws.close(None).await.unwrap();
    let hub = s.rig.state.hub.clone();
    let bot = jelly.id;
    wait_for("the bot to drop", || {
        let gone = !hub.presence().is_connected(bot);
        async move { gone.then_some(()) }
    })
    .await;

    s.says(who, "Hey space, pause stream.");
    tokio::time::sleep(SILENCE).await;
    let pressed = s
        .rig
        .store
        .control_pressed_since((jelly.id, s.rig.channel), "jf-playpause", 0)
        .await
        .unwrap();
    assert!(!pressed, "an offline bot was pressed");
}

#[tokio::test]
async fn a_call_that_started_before_the_switch_presses_nothing() {
    let rig = Rig::start("spoken-stream-before", 1).await;
    rig.store
        .set_call_transcription(TranscriptionMode::Always)
        .await
        .unwrap();
    let s = Scene {
        addr: serve(rig.state.clone()).await,
        rig,
    };
    let mut jelly = s.bot("jelly", controls(None)).await;
    s.stream(&jelly, true).await;
    let who = &s.rig.people[0];
    s.on_the_call(who).await;
    let body = json!({ "voice_commands": true });
    s.rig
        .call(&s.rig.admin, "PATCH", "/space/settings", Some(body))
        .await;
    tokio::time::sleep(REFRESH).await;

    s.says(who, "Hey space, pause stream.");
    no_press(&mut jelly).await;
}
