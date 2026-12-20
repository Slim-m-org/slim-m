// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A seek and the per-title choices a bot states on its watch session, used
//! through the same route as any call control.
//! See docs/decisions/0045-bot-contributed-ui.md and 0050.

use super::bot_ui::{register, use_entry, voice_channel};
use super::*;

fn controls() -> Value {
    json!({ "call_controls": [
        { "id": "jf-captions", "label": "Captions", "icon": "captions",
          "options": [{ "id": "off", "label": "Off" }, { "id": "old", "label": "Old" }] }
    ]})
}

fn session(player: Value) -> Value {
    json!({
        "item_id": "item-1", "title": "A Film", "duration_ms": 5_400_000,
        "playing": true, "position_ms": 0, "player": player,
    })
}

fn player() -> Value {
    json!({
        "seek_control_id": "jf-seek",
        "choices": [{ "control_id": "jf-captions",
            "options": [{ "id": "off", "label": "Off" }, { "id": "s2", "label": "English" }] }]
    })
}

fn pick(entry: &str, option: Option<&str>) -> Value {
    let mut body = json!({ "surface": "call_control", "entry_id": entry });
    if let Some(option) = option {
        body["option_id"] = json!(option);
    }
    body
}

async fn put_session(w: &World, channel: ChannelId, token: &str, body: Value) {
    let uri = format!("/channels/{channel}/watch-session");
    let (status, _) = call(w, "PUT", &uri, token, Some(body)).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
}

/// A call with the member and both bots on it, and the bot's controls registered.
async fn on_a_call(w: &World) -> ChannelId {
    let channel = voice_channel(w).await;
    for user in [w.alice.0, w.bot.0, w.other_bot.0] {
        w.state.voice.record_heartbeat_reporting_new(user, channel);
    }
    register(w, &w.bot.1, controls()).await;
    channel
}

async fn heard(w: &World, channel: ChannelId, body: Value) -> Value {
    let addr = serve(w.state.clone()).await;
    let mut bot = connect(w, addr, &w.bot.1).await;
    let (status, _) = use_entry(w, channel, &w.alice.1, body).await;
    assert_eq!(status, StatusCode::OK);
    frame_of_kind(&mut bot, "interaction.created")
        .await
        .expect("the bot hears it")
}

#[tokio::test]
async fn a_seek_reaches_the_bot_as_the_milliseconds_under_the_seek_id() {
    let w = world().await;
    let channel = on_a_call(&w).await;
    put_session(&w, channel, &w.bot.1, session(player())).await;
    let frame = heard(&w, channel, pick("jf-seek", Some("125000"))).await;
    assert_eq!(frame["custom_id"], "jf-seek");
    assert_eq!(frame["option_id"], "125000");
}

#[tokio::test]
async fn a_seek_target_must_be_whole_milliseconds_within_the_film() {
    let w = world().await;
    let channel = on_a_call(&w).await;
    put_session(&w, channel, &w.bot.1, session(player())).await;
    for bad in [
        None,
        Some(""),
        Some("-5"),
        Some("1.5"),
        Some("1e3"),
        Some("5400001"),
    ] {
        let (status, _) = use_entry(&w, channel, &w.alice.1, pick("jf-seek", bad)).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{bad:?}");
    }
    let (end, _) = use_entry(&w, channel, &w.alice.1, pick("jf-seek", Some("5400000"))).await;
    assert_eq!(end, StatusCode::OK);
}

#[tokio::test]
async fn a_seek_without_a_known_length_stops_at_the_general_ceiling() {
    let w = world().await;
    let channel = on_a_call(&w).await;
    let mut open = session(player());
    open["duration_ms"] = Value::Null;
    put_session(&w, channel, &w.bot.1, open).await;
    let (far, _) = use_entry(&w, channel, &w.alice.1, pick("jf-seek", Some("604800001"))).await;
    assert_eq!(far, StatusCode::BAD_REQUEST);
    let (ok, _) = use_entry(&w, channel, &w.alice.1, pick("jf-seek", Some("604800000"))).await;
    assert_eq!(ok, StatusCode::OK);
}

#[tokio::test]
async fn a_seek_is_refused_once_the_session_ended_or_when_another_bot_owns_it() {
    let w = world().await;
    let channel = on_a_call(&w).await;
    put_session(
        &w,
        channel,
        &w.other_bot.1,
        session(json!({ "seek_control_id": "jf-seek" })),
    )
    .await;
    let (status, _) = use_entry(&w, channel, &w.alice.1, pick("jf-seek", Some("1000"))).await;
    assert_eq!(status, StatusCode::NOT_FOUND, "the session is the rival's");

    let uri = format!("/channels/{channel}/watch-session");
    call(&w, "DELETE", &uri, &w.other_bot.1, None).await;
    put_session(&w, channel, &w.bot.1, session(player())).await;
    call(&w, "DELETE", &uri, &w.bot.1, None).await;
    let (status, _) = use_entry(&w, channel, &w.alice.1, pick("jf-seek", Some("1000"))).await;
    assert_eq!(status, StatusCode::NOT_FOUND, "the session ended");
}

#[tokio::test]
async fn a_seek_still_needs_the_member_on_the_call() {
    let w = world().await;
    let channel = on_a_call(&w).await;
    put_session(&w, channel, &w.bot.1, session(player())).await;
    let (status, _) = use_entry(&w, channel, &w.bob.1, pick("jf-seek", Some("1000"))).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn a_registered_seek_control_keeps_its_permission() {
    let w = world().await;
    let channel = voice_channel(&w).await;
    for user in [w.alice.0, w.bot.0] {
        w.state.voice.record_heartbeat_reporting_new(user, channel);
    }
    let gated = json!({ "call_controls": [
        { "id": "jf-seek", "label": "Seek", "permission": Permissions::MANAGE_MESSAGES.bits() }
    ]});
    register(&w, &w.bot.1, gated).await;
    let only_seek = json!({ "seek_control_id": "jf-seek" });
    put_session(&w, channel, &w.bot.1, session(only_seek)).await;
    let (status, _) = use_entry(&w, channel, &w.alice.1, pick("jf-seek", Some("1000"))).await;
    assert_eq!(status, StatusCode::NOT_FOUND, "the gate holds for a seek");
}

#[tokio::test]
async fn a_live_choice_is_accepted_beside_the_registered_options() {
    let w = world().await;
    let channel = on_a_call(&w).await;
    let (before, _) = use_entry(&w, channel, &w.alice.1, pick("jf-captions", Some("s2"))).await;
    assert_eq!(before, StatusCode::NOT_FOUND, "no session offers s2 yet");

    put_session(&w, channel, &w.bot.1, session(player())).await;
    let frame = heard(&w, channel, pick("jf-captions", Some("s2"))).await;
    assert_eq!(frame["option_id"], "s2");
    let frame = heard(&w, channel, pick("jf-captions", Some("old"))).await;
    assert_eq!(
        frame["option_id"], "old",
        "an older app's option still works"
    );

    let (unknown, _) = use_entry(&w, channel, &w.alice.1, pick("jf-captions", Some("zz"))).await;
    assert_eq!(unknown, StatusCode::NOT_FOUND);
    let (missing, _) = use_entry(&w, channel, &w.alice.1, pick("jf-captions", None)).await;
    assert_eq!(missing, StatusCode::BAD_REQUEST);
}
