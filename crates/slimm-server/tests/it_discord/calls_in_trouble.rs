// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's call when something is in the way: a media server that hangs or refuses, a bot that
//! asks for too much, and rights that go at a bad moment.

use std::time::{Duration, Instant};

use futures_util::SinkExt;
use serde_json::{Value, json};
use slimm_server::permissions::Permissions;
use tokio_tungstenite::connect_async;
use tokio_tungstenite::tungstenite::{Error, Message};

use super::calls::{Dialed, SPEAKER, Stage, frame, identify};

/// Joins the lounge and gets as far as a bot that is in the media server's room.
async fn joined(name: &str) -> (Stage, Dialed, String) {
    let mut stage = Stage::start(name, SPEAKER).await;
    let lounge = stage.lounge.clone();
    let (token, mut call, _) = stage.join(&lounge).await;
    call.say(json!({"op": "joined"})).await;
    (stage, call, token)
}

/// What the media server was asked to show of the bot, in order.
fn shown(stage: &Stage) -> Vec<Value> {
    let updates = stage.sfu.updates.lock().unwrap();
    let signs = updates
        .iter()
        .map(|one| one["attributes"]["deafened"].clone());
    signs.filter(|sign| !sign.is_null()).collect()
}

async fn until(what: &str, mut is: impl FnMut() -> bool) {
    for _ in 0..200 {
        if is() {
            return;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    panic!("{what}");
}

fn rights(speak: bool, deaf: bool) -> Value {
    json!({"op": "rights", "speak": speak, "deaf": deaf})
}

#[tokio::test]
async fn a_lost_right_does_not_wait_for_a_media_server_that_hangs() {
    let (mut stage, mut call, _) = joined("trouble-slow").await;
    let lounge = stage.lounge.clone();
    stage.sfu.delay_updates(Duration::from_secs(4));
    stage.ask(Some(&lounge), (false, true)).await;
    assert_eq!(call.next().await, rights(true, true));
    until("nothing was shown", || !shown(&stage).is_empty()).await;
    let began = Instant::now();
    let ends = async {
        let end = call.next().await;
        (end, began.elapsed())
    };
    let ((), (end, after)) = tokio::join!(stage.deny(&lounge, Permissions::CONNECT), ends);
    assert_eq!(end["op"], "end");
    assert!(after < Duration::from_secs(2), "it took {after:?}");
}

#[tokio::test]
async fn a_bot_listens_again_only_once_everybody_can_see_it() {
    let (mut stage, mut call, _) = joined("trouble-sign").await;
    let lounge = stage.lounge.clone();
    stage.ask(Some(&lounge), (false, true)).await;
    assert_eq!(call.next().await, rights(true, true), "deaf at once");
    until("deaf was not shown", || shown(&stage).len() == 1).await;
    // Long enough for the answer to be in, so that the next change is a new request.
    tokio::time::sleep(Duration::from_millis(300)).await;

    stage.sfu.fail_updates(true);
    stage.ask(Some(&lounge), (false, false)).await;
    until("no attempt was made", || shown(&stage).len() == 2).await;
    let early = tokio::time::timeout(Duration::from_millis(700), call.next()).await;
    assert!(
        early.is_err(),
        "the bot listens behind a sign that says it does not: {early:?}"
    );

    stage.sfu.fail_updates(false);
    assert_eq!(
        call.next().await,
        rights(true, false),
        "tried again by itself"
    );
    let shown = shown(&stage);
    assert_eq!(shown.last(), Some(&json!("")), "{shown:?}");
}

#[tokio::test]
async fn a_bot_without_any_session_leaves_its_call() {
    let (stage, mut call, _) = joined("trouble-session").await;
    stage.live.leave().await;
    assert_eq!(call.next().await["op"], "end");
}

#[tokio::test]
async fn a_call_that_broke_is_not_set_up_again_without_the_right() {
    let (mut stage, call, _) = joined("trouble-restart").await;
    let lounge = stage.lounge.clone();
    drop(call);
    stage.deny(&lounge, Permissions::CONNECT).await;
    while !stage.live.next("VOICE_STATE_UPDATE").await["channel_id"].is_null() {}
    while let Ok(mut again) = stage.bridge.try_recv() {
        assert_eq!(again.next().await["op"], "start");
        assert_eq!(again.next().await["op"], "end", "a call without the right");
    }
}

#[tokio::test]
async fn a_call_that_broke_does_not_squeeze_into_a_full_room() {
    let (mut stage, call, _) = joined("trouble-full").await;
    let admin = &stage.world.app.admin;
    stage.sfu.seat(&[admin.id]);
    let path = format!("/channels/{}", stage.lounge);
    let full = json!({"name": "lounge", "user_limit": 1});
    stage.world.native(&admin.token, "PATCH", &path, full).await;
    drop(call);
    while !stage.live.next("VOICE_STATE_UPDATE").await["channel_id"].is_null() {}
    assert!(stage.bridge.try_recv().is_err(), "it was not set up again");
}

#[tokio::test]
async fn a_right_that_goes_before_the_bridge_answered_ends_the_call() {
    let mut stage = Stage::start("trouble-early", SPEAKER).await;
    let lounge = stage.lounge.clone();
    stage.ask(Some(&lounge), (false, false)).await;
    let mut call = stage.dialed().await;
    assert_eq!(call.next().await["op"], "start");
    stage.deny(&lounge, Permissions::CONNECT).await;
    assert_eq!(call.next().await["op"], "end");
}

#[tokio::test]
async fn one_call_takes_only_so_many_connections() {
    let (mut stage, _call, token) = joined("trouble-connections").await;
    for number in 1..=32 {
        let mut bot = stage.voice(identify(&token)).await;
        let pipe = stage.dialed().await;
        assert_eq!(pipe.path, "/v1/voice", "connection {number}");
        bot.close(None).await.unwrap();
    }
    let mut bot = stage.voice(identify(&token)).await;
    assert_eq!(frame(&mut bot).await, Err(4021));
    assert!(stage.bridge.try_recv().is_err());
}

#[tokio::test]
async fn one_connection_says_only_so_much() {
    let (mut stage, _call, token) = joined("trouble-frames").await;
    let mut bot = stage.voice(identify(&token)).await;
    let mut pipe = stage.dialed().await;
    assert_eq!(pipe.next().await["op"], 0);
    let beat = json!({"op": 3, "d": 1});
    for _ in 0..241 {
        bot.send(Message::Text(beat.to_string())).await.unwrap();
    }
    for number in 1..=240 {
        assert_eq!(pipe.next().await, beat, "frame {number}");
    }
    assert_eq!(frame(&mut bot).await, Err(4021));
}

#[tokio::test]
async fn an_address_may_guess_only_so_often() {
    let (stage, _call, _) = joined("trouble-guesses").await;
    let address = format!("ws://{}/gateway/voice?v=8", stage.addr);
    for guess in 0..30 {
        let (mut socket, _) = match connect_async(&address).await {
            Ok(open) => open,
            Err(Error::Http(refusal)) => {
                assert_eq!(refusal.status(), 429);
                assert!(guess >= 10, "refused after {guess} guesses");
                return;
            }
            Err(error) => panic!("{error}"),
        };
        frame(&mut socket).await.unwrap();
        let wrong = identify(&format!("guess {guess}")).to_string();
        socket.send(Message::Text(wrong)).await.unwrap();
        assert_eq!(frame(&mut socket).await, Err(4004));
    }
    panic!("thirty wrong tokens from one address and no end");
}
