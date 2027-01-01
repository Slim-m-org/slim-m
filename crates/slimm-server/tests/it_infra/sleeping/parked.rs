// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! App sockets whose app side a front door keeps while the server sleeps. This test is the door.

use std::os::unix::net::{UnixListener, UnixStream};
use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use slimm_server::ids::UserId;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;

use super::rig::{Space, call, get_from, now_ms, wait_until};
use crate::support::ws::{Client, read_frame, read_frame_of_type, wait_for_frame};

const SLEEPS: usize = 5;
/// For a longer run by hand.
const SLEEPS_FROM: &str = "SLIMM_TEST_SLEEPS";

async fn first_frame(space: &Space, frame: Value, is_door: bool) -> (Client, Value) {
    let url = format!("ws://{}/ws", space.address());
    let mut request = url.into_client_request().unwrap();
    if is_door {
        let mark = "1".parse().unwrap();
        request.headers_mut().insert("x-slimm-door", mark);
    }
    let (mut socket, _) = tokio_tungstenite::connect_async(request).await.unwrap();
    socket.send(Message::Text(frame.to_string())).await.unwrap();
    let answer = read_frame(&mut socket).await;
    (socket, answer)
}

async fn hello(space: &Space, token: &str) -> Client {
    let (_, ticket) = call(space, "POST", "/auth/ws-ticket", token, None).await;
    let frame = json!({"type": "hello", "ticket": ticket["ticket"], "protocol": 1, "active": true});
    let (socket, answer) = first_frame(space, frame, true).await;
    assert_eq!(answer["type"], "hello", "{answer}");
    socket
}

async fn resume(space: &Space, state: &str) -> (Client, Value) {
    first_frame(space, json!({"type": "resume", "state": state}), true).await
}

/// The state a socket is left with, after which the server closes it, and whether anybody's
/// presence was told on it before.
async fn parked(mut socket: Client) -> (String, bool) {
    let mut is_told = false;
    let frame = loop {
        let frame = read_frame(&mut socket).await;
        match frame["type"].as_str() {
            Some("park") => break frame,
            kind => is_told |= kind == Some("presence.changed"),
        }
    };
    let after = tokio::time::timeout(Duration::from_secs(10), socket.next()).await;
    let after = after.expect("the socket is closed");
    assert!(!matches!(after, Some(Ok(Message::Text(_)))), "{after:?}");
    (frame["state"].as_str().unwrap().to_owned(), is_told)
}

#[tokio::test]
async fn an_app_stays_connected_over_many_sleeps_and_nobody_is_told() {
    let space = Space::new("slimm-park").await;
    let (ann, ann_token) = space.add_person("ann").await;
    let (_, ben_token) = space.add_person("ben").await;
    let mut server = space.start();
    let mut anns = hello(&space, &ann_token).await;
    let mut bens = hello(&space, &ben_token).await;
    read_frame_of_type(&mut anns, "presence.changed").await;

    assert_eq!(server.ask("sleep")["because"], json!(["connections"]));
    wait_until("only the quiet time is missing", || {
        server.ask_to_park()["because"] == json!(["not_quiet_yet"])
    });
    assert_eq!(server.ask("status")["parkable"], 2);
    let mut first = None;
    let asked = std::env::var(SLEEPS_FROM).ok();
    let sleeps = asked.map_or(SLEEPS, |number| number.parse().unwrap());
    for sleep in 0..sleeps {
        let mut verdict = json!({});
        wait_until("the server parks its sockets", || {
            verdict = server.ask_to_park();
            verdict["sleep"] == true
        });
        // Both are here, so the others will be told when one of them turns idle.
        let idle_at = verdict["next_due_at"]
            .as_i64()
            .expect("somebody turns idle");
        assert!(idle_at > now_ms() && idle_at < now_ms() + 11 * 60_000);
        let (anns_left, is_ann_told) = parked(anns).await;
        let (bens_left, is_ben_told) = parked(bens).await;
        assert!(sleep == 0 || !(is_ann_told || is_ben_told), "sleep {sleep}");
        let states = (anns_left, bens_left);
        assert_eq!(server.ended().code(), Some(0));

        server = space.start();
        if sleep == sleeps - 1 {
            last(
                space,
                server,
                (states, first),
                (&ann.to_string(), &ben_token),
            )
            .await;
            return;
        }
        let answer;
        (anns, answer) = resume(&space, &states.0).await;
        assert_eq!(answer, json!({"type": "resumed", "published": 0}));
        let answer;
        (bens, answer) = resume(&space, &states.1).await;
        assert_eq!(answer, json!({"type": "resumed", "published": 0}));
        first.get_or_insert(states.0);
    }
}

/// The last wake: a state of an earlier sleep and one of a session that is over are refused, the
/// others hear of it, and a message reaches the socket that came back.
async fn last(
    space: Space,
    _server: super::rig::Server,
    ((anns, bens), first): ((String, String), Option<String>),
    (ann, ben_token): (&str, &str),
) {
    let (_, answer) = resume(&space, &first.unwrap()).await;
    assert_eq!(answer, json!({"type": "error", "message": "resync"}));
    let resumed = json!({"type": "resume", "state": anns});
    let (_, answer) = first_frame(&space, resumed, false).await;
    assert_eq!(answer["type"], "error", "only the door takes a socket up");
    space.end_sessions_of(ann).await;
    let (_, answer) = resume(&space, &anns).await;
    assert_eq!(answer, json!({"type": "error", "message": "resync"}));

    let (mut bens, answer) = resume(&space, &bens).await;
    assert_eq!(answer, json!({"type": "resumed", "published": 0}));
    let gone = read_frame_of_type(&mut bens, "presence.changed").await;
    assert_eq!(
        (&gone["user_id"], &gone["status"]),
        (&json!(ann), &json!("offline"))
    );

    let channel = space.general().await;
    let message = json!({"id": uuid::Uuid::now_v7(), "content": "Tea?"});
    let path = format!("/channels/{channel}/messages");
    let (status, sent) = call(&space, "POST", &path, ben_token, Some(message)).await;
    assert!((200..300).contains(&status), "{status} {sent}");
    let created = read_frame_of_type(&mut bens, "message.created").await;
    assert_eq!(created["message"]["content"], "Tea?");
}

/// What a server leaves that parked the one socket of `user`.
async fn leave_parked(space: &Space, user: UserId) {
    space.leave_sockets(json!([{
        "user": user.to_string(),
        "device": space.device_of(&user.to_string()).await,
        "last_active_at": now_ms(),
        "is_told_idle": false,
    }]));
}

/// Ann turns to another Space a moment before the sleep, so nobody has been told: the next server does.
#[tokio::test]
async fn a_switch_that_had_not_settled_before_the_sleep_is_told_after_it() {
    let space = Space::new("slimm-park-switch").await;
    let (ann, ann_token) = space.add_person("ann").await;
    let (_, ben_token) = space.add_person("ben").await;
    let mut server = space.start();
    let mut anns = hello(&space, &ann_token).await;
    let bens = hello(&space, &ben_token).await;
    read_frame_of_type(&mut anns, "presence.changed").await;
    let switched = json!({"type": "viewing", "channel_ids": [], "elsewhere": true});
    anns.send(Message::Text(switched.to_string()))
        .await
        .unwrap();
    anns.send(Message::Text(json!({"type": "ping"}).to_string()))
        .await
        .unwrap();
    read_frame_of_type(&mut anns, "pong").await;
    let at_once = json!({"ask": "sleep", "park": true, "quiet_ms": 0});
    wait_until("the server parks its sockets", || {
        server.ask_with(&at_once)["sleep"] == true
    });
    let (anns, _) = parked(anns).await;
    let (bens, _) = parked(bens).await;
    server.ended();

    let _server = space.start();
    let (_anns, _) = resume(&space, &anns).await;
    let (mut bens, _) = resume(&space, &bens).await;
    let told = read_frame_of_type(&mut bens, "presence.changed").await;
    assert_eq!(told["user_id"], json!(ann.to_string()));
    assert_eq!(told["elsewhere"], true, "{told}");
}

/// The door holds two apps and reads for somebody before it has brought those back.
#[tokio::test]
async fn whoever_was_parked_counts_as_here_until_the_door_had_its_time() {
    let space = Space::new("slimm-park-places").await;
    let (ann, _) = space.add_person("ann").await;
    let (_, ben_token) = space.add_person("ben").await;
    leave_parked(&space, ann).await;
    let mut server = space.start();
    let path = format!("/presence?ids={ann}");
    let (_, seen) = call(&space, "GET", &path, &ben_token, None).await;
    assert_eq!(seen[0]["status"], "online");

    // The due things wait as long, and then she is gone like anybody whose connection broke.
    wait_until("nobody waits for her any more", || {
        let because = server.ask("status")["awake_because"].clone();
        !because.as_array().unwrap().contains(&json!("resuming"))
    });
    let (_, seen) = call(&space, "GET", &path, &ben_token, None).await;
    assert_eq!(seen[0]["status"], "offline");
}

/// Started for something due while the door is down: nobody says a word, and the next sleep comes all the same.
#[tokio::test]
async fn without_a_door_it_goes_back_to_sleep_by_itself() {
    let space = Space::new("slimm-park-no-door").await;
    let (ann, _) = space.add_person("ann").await;
    leave_parked(&space, ann).await;
    let mut server = space.start();
    let nobody_came = json!({"ask": "sleep", "park": true, "quiet_ms": 600_000});
    wait_until("the server sleeps", || {
        server.ask_with(&nobody_came)["sleep"] == true
    });
    assert_eq!(server.ended().code(), Some(0));
}

/// The door says that it brought back what it could, so nothing waits out the three seconds.
#[tokio::test]
async fn whoever_is_not_back_when_the_door_is_done_is_gone_at_once() {
    let space = Space::new("slimm-park-attached").await;
    let (ann, _) = space.add_person("ann").await;
    let (_, ben_token) = space.add_person("ben").await;
    leave_parked(&space, ann).await;
    let mut server = space.start();
    let status = server.ask("attached");
    let because = status["awake_because"].as_array().unwrap();
    assert!(!because.contains(&json!("resuming")), "{status}");
    let (_, seen) = call(
        &space,
        "GET",
        &format!("/presence?ids={ann}"),
        &ben_token,
        None,
    )
    .await;
    assert_eq!(seen[0]["status"], "offline");
}

/// The listener as standard input and as a Unix socket, which no module can reach.
#[tokio::test]
async fn a_unix_socket_as_standard_input_serves_and_outlives_the_server() {
    let space = Space::new("slimm-sleep-unix").await;
    let path = space.dir.join("space.sock");
    let listener = UnixListener::bind(&path).unwrap();
    let mut server = space.start_on_stdin(&listener);
    assert_eq!(server.ask("sleep")["sleep"], true);
    server.ended();

    let waits = get_from(UnixStream::connect(&path), "/healthz");
    let _next = space.start_on_stdin(&listener);
    assert_eq!(waits.join().unwrap().unwrap(), 200);
}

/// Without a door's mark a socket is what it always was.
#[tokio::test]
async fn an_ordinary_socket_is_never_parked() {
    let space = Space::new("slimm-park-ordinary").await;
    let (_, token) = space.add_person("ann").await;
    let mut server = space.start();
    let (_, ticket) = call(&space, "POST", "/auth/ws-ticket", &token, None).await;
    let frame = json!({"type": "hello", "ticket": ticket["ticket"], "protocol": 1});
    let (mut socket, answer) = first_frame(&space, frame, false).await;
    assert_eq!(answer["type"], "hello");
    assert_eq!(server.ask_to_park()["because"], json!(["connections"]));
    let park = wait_for_frame(&mut socket, "park", Duration::from_millis(300)).await;
    assert!(park.is_none());
}

/// One app is parked by a server that heard of `messages`; the note it left, changed by `change`,
/// then meets the next one. What that says of the events it missed.
async fn resumed_after(messages: usize, change: impl FnOnce(&mut Value)) -> u64 {
    let space = Space::new("slimm-park-count").await;
    let (_, token) = space.add_person("ann").await;
    let channel = space.general().await;
    let mut server = space.start();
    let mut app = hello(&space, &token).await;
    for number in 0..messages {
        let message = json!({"id": uuid::Uuid::now_v7(), "content": number.to_string()});
        let path = format!("/channels/{channel}/messages");
        let (status, sent) = call(&space, "POST", &path, &token, Some(message)).await;
        assert!((200..300).contains(&status), "{status} {sent}");
    }
    let at_once = json!({"ask": "sleep", "park": true, "quiet_ms": 0});
    wait_until("the server parks its socket", || {
        server.ask_with(&at_once)["sleep"] == true
    });
    for number in 0..messages {
        let created = read_frame_of_type(&mut app, "message.created").await;
        assert_eq!(created["message"]["content"], number.to_string());
    }
    let (state, _) = parked(app).await;
    server.ended();

    let note = std::fs::read(space.note()).unwrap();
    let mut note: Value = serde_json::from_slice(&note).unwrap();
    let counted = note["published"].as_u64().expect("the note has the number");
    assert!(counted >= messages as u64, "{note}");
    change(&mut note);
    std::fs::write(space.note(), note.to_string()).unwrap();
    let _server = space.start();
    assert!(!space.note().exists(), "a crash from now on leaves none");
    let (_, answer) = resume(&space, &state).await;
    assert_eq!(answer["type"], "resumed", "{answer}");
    answer["published"].as_u64().unwrap()
}

#[tokio::test]
async fn everything_sent_before_the_sleep_is_heard_and_counted_and_nothing_was_missed() {
    assert_eq!(resumed_after(3, |_| {}).await, 0);
}

#[tokio::test]
async fn a_change_stored_after_the_sockets_were_parked_is_told_of_as_missed() {
    let one_more =
        |note: &mut Value| note["published"] = json!(note["published"].as_u64().unwrap() + 1);
    assert_eq!(resumed_after(1, one_more).await, 1);
}

#[tokio::test]
async fn a_note_without_the_number_counts_as_one_missed() {
    let without = |note: &mut Value| {
        note.as_object_mut().unwrap().remove("published");
    };
    assert_eq!(resumed_after(1, without).await, 1);
}
