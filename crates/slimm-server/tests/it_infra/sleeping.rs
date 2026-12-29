// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The server ending by itself when it is asked and nobody needs it, run as the real binary with a
//! listener this test holds, the way a supervisor does.
//!
//! Every start here finds the note of an earlier sleep, because a start from that does not wait for
//! a quiet minute first; `sleep/work/tests.rs` has that minute with a stopped clock.

mod calls;
mod copies;
mod kills;
mod memory;
mod parked;
mod pushes;
mod read_only;
mod rig;

use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::time::Duration;

use rig::{Space, get, now_ms, pause};
use serde_json::{Value, json};

const HOUR_MS: i64 = 60 * 60 * 1000;

#[tokio::test]
async fn an_idle_server_falls_asleep_and_the_next_one_goes_on() {
    let space = Space::new("slimm-sleep-idle").await;
    let mut server = space.start();
    assert!(!space.note().exists(), "the note of the last sleep is gone");
    let mode = space.socket().metadata().unwrap().permissions().mode();
    assert_eq!(mode & 0o777, 0o600);

    let status = server.ask("status");
    assert_eq!(status["awake_because"], json!([]));
    assert_eq!(status["connections"], 0);
    assert_eq!(status["next_due_at"], Value::Null);

    assert_eq!(
        server.ask("sleep"),
        json!({"sleep": true, "next_due_at": null})
    );
    assert_eq!(server.ended().code(), Some(0));
    let note: Value = serde_json::from_slice(&std::fs::read(space.note()).unwrap()).unwrap();
    assert_eq!(note["next_due_at"], Value::Null);
    assert!(note["slept_at"].as_i64().unwrap() <= now_ms());
    assert!(!space.wal().exists(), "the database was closed");

    // Comes while nobody runs, waits in the listener and is answered by the next server.
    let waits = get(space.address(), "/healthz");
    let _next = space.start();
    assert_eq!(waits.join().unwrap().unwrap(), 200);
}

/// A store left open by the test itself keeps the log there however well the server closed its own.
#[tokio::test]
async fn whoever_only_visited_the_database_has_closed_it() {
    let space = Space::new("slimm-sleep-visited").await;
    space.add_person("ann").await;
    // Longer than the look at the log waits that every write is followed by.
    pause(Duration::from_millis(300)).await;
    assert_eq!(space.open_here(), Vec::<std::path::PathBuf>::new());
    assert!(!space.wal().exists(), "and so the log is gone");
}

/// The answer says whether the asker is known, and the same decides whether the visit counts.
#[tokio::test]
async fn neither_a_stranger_nor_a_request_in_the_background_keeps_it_awake() {
    let space = Space::new("slimm-sleep-strangers").await;
    let (_, token) = space.add_person("ann").await;
    let cases = [
        ("/version", "made up", None, false, true),
        ("/me", "made up", None, false, true),
        ("/me", &token, Some("x-slimm-background"), true, true),
        ("/me", &token, None, true, false),
        ("/invites", "made up", None, false, true),
        ("/invites", &token, None, true, false),
    ];
    for (path, token, header, is_known, sleeps) in cases {
        space.leave_note();
        let mut server = space.start();
        // Writes run on a task of their own.
        let method = match path {
            "/invites" => reqwest::Method::POST,
            _ => reqwest::Method::GET,
        };
        let mut asked = reqwest::Client::new()
            .request(method, format!("http://{}{path}", space.address()))
            .header("connection", "close")
            .bearer_auth(token)
            .json(&serde_json::json!({}));
        if let Some(header) = header {
            asked = asked.header(header, "1");
        }
        let answer = asked.send().await.unwrap();
        let what = format!("{path} {header:?}");
        assert_eq!(
            answer.headers().contains_key("x-slimm-known"),
            is_known,
            "{what}"
        );
        drop(answer);
        rig::wait_until("the connection is gone", || {
            server.ask("status")["connections"] == 0
        });
        assert_eq!(server.ask("sleep")["sleep"], sleeps, "{what}");
    }
}

/// Its screen asks every few seconds whether it is in, for up to thirty days.
#[tokio::test]
async fn somebody_who_waits_to_be_let_in_does_not_keep_it_awake() {
    let space = Space::new("slimm-sleep-waiting").await;
    let (_, token) = space.add_person("ann").await;
    let wait = "INSERT INTO pending_members (user_id, since, rules_due, approval_due)
                SELECT id, unixepoch() * 1000, 0, 1 FROM users RETURNING 1";
    space.number(wait).await;
    space.leave_note();
    let mut server = space.start();
    let answer = reqwest::Client::new()
        .get(format!("http://{}/join/status", space.address()))
        .header("connection", "close")
        .bearer_auth(token)
        .send()
        .await
        .unwrap();
    assert_eq!(answer.status(), 200);
    assert!(!answer.headers().contains_key("x-slimm-known"));
    drop(answer);
    rig::wait_until("the connection is gone", || {
        server.ask("status")["connections"] == 0
    });
    assert_eq!(server.ask("sleep")["sleep"], true);
}

/// So that the front door can answer it in place of a server that is not there.
#[tokio::test]
async fn the_note_of_a_sleep_has_the_version_answer() {
    let space = Space::new("slimm-sleep-version").await;
    let mut server = space.start();
    let (_, version) = rig::call(&space, "GET", "/version", "", None).await;
    assert!(version["version"].is_string());
    rig::wait_until("it sleeps", || server.ask("sleep")["sleep"] == true);
    server.ended();
    let note: Value = serde_json::from_slice(&std::fs::read(space.note()).unwrap()).unwrap();
    assert_eq!(note["version_answer"], version);
}

#[tokio::test]
async fn without_the_setting_there_is_no_socket_and_the_usual_port() {
    let space = Space::new("slimm-sleep-off").await;
    let port = std::net::TcpListener::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap();
    let mut server = space.start_plain(port.port());
    rig::wait_until("the port answers", || {
        std::net::TcpStream::connect(port).is_ok()
    });
    assert!(!space.socket().exists());
    server.stop();
    assert!(
        !space.note().exists(),
        "an ordinary stop is not a sleep and leaves no note"
    );
}

#[tokio::test]
async fn an_open_connection_keeps_the_server_awake_and_so_does_the_moment_after_it() {
    let space = Space::new("slimm-sleep-connected").await;
    let (_, token) = space.add_person("ann").await;
    let mut server = space.start();
    rig::call(&space, "GET", "/me", &token, None).await;
    let held = std::net::TcpStream::connect(space.address()).unwrap();
    rig::wait_until("the connection counts", || {
        server.ask("status")["connections"] == 1
    });
    let refused = server.ask("sleep");
    assert_eq!(refused["sleep"], false);
    assert_eq!(refused["because"], json!(["connections"]));

    drop(held);
    rig::wait_until("the connection is gone", || {
        server.ask("status")["connections"] == 0
    });
    let refused = server.ask("sleep");
    assert_eq!(refused["because"], json!(["not_quiet_yet"]));
    let left = refused["ask_again_at"].as_i64().unwrap() - now_ms();
    assert!((1_000..=5_000).contains(&left), "{left}");
    assert_eq!(
        server.ask("status")["awake_because"],
        json!(["not_quiet_yet"])
    );
    let asked = json!({"ask": "sleep", "quiet_ms": 0});
    assert_eq!(
        server.ask_with(&asked)["sleep"],
        true,
        "the asker may be in a hurry"
    );
    assert_eq!(server.ended().code(), Some(0));
}

/// Whoever arrives while the server makes up its mind is answered, by this server or the next.
#[tokio::test]
async fn a_request_during_the_decision_is_never_lost() {
    let space = Space::new("slimm-sleep-race").await;
    let (_, token) = space.add_person("ann").await;
    let step = rig::Server::time_to_sleep(&space) * 3 / 2 / 40;
    let (mut stayed, mut slept) = (0, 0);
    for round in 0..40u32 {
        space.leave_note();
        let mut server = space.start();
        let ask = server.ask_later("sleep");
        pause(step * round).await;
        let visit = rig::get_as(space.address(), "/me", &token);
        let verdict = ask.join().unwrap();
        let _next = if verdict["sleep"] == true {
            slept += 1;
            assert_eq!(server.ended().code(), Some(0));
            Some(space.start())
        } else {
            stayed += 1;
            None
        };
        let answer = visit.join().unwrap();
        assert_eq!(answer.expect("an answer"), 200, "round {round}: {verdict}");
    }
    println!("stayed {stayed}, slept {slept}");
    assert!(slept > 0 && stayed > 0, "stayed {stayed}, slept {slept}");
}

#[tokio::test]
async fn what_is_due_later_is_named_and_done_once_after_the_wake() {
    let space = Space::new("slimm-sleep-due").await;
    let closes = now_ms() + HOUR_MS;
    space.add_poll(closes).await;
    let mut server = space.start();
    assert_eq!(
        server.ask("sleep"),
        json!({"sleep": true, "next_due_at": closes})
    );
    server.ended();

    // The hour passes: the clock of the test is the poll's.
    space.move_poll(now_ms() - 1000).await;
    let mut server = space.start();
    rig::wait_until("the end of the poll is told", || {
        server.ask("status")["next_due_at"] == Value::Null
    });
    assert_eq!(space.ends_told().await, 1);
    rig::wait_until("the server sleeps again", || {
        server.ask("sleep")["sleep"] == true
    });
    server.ended();
}

#[tokio::test]
async fn something_due_in_a_moment_is_waited_for_awake() {
    let space = Space::new("slimm-sleep-soon").await;
    let closes = now_ms() + 12_000;
    space.add_poll(closes).await;
    let mut server = space.start();
    let refused = server.ask("sleep");
    assert_eq!(refused["because"], json!(["due"]));
    assert_eq!(refused["next_due_at"], closes);
}

#[tokio::test]
async fn an_unknown_question_gets_an_error_and_harms_nothing() {
    let space = Space::new("slimm-sleep-nonsense").await;
    let mut server = space.start();
    assert!(server.ask("nap")["error"].is_string());
    server.talk_again();
    assert_eq!(server.ask("sleep")["sleep"], true);
    server.ended();
}

#[tokio::test]
async fn a_control_socket_another_server_answers_on_is_not_taken_over() {
    let space = Space::new("slimm-sleep-twice").await;
    let mut first = space.start();
    let second = space.start_unwatched();
    let output = second.wait_with_output().unwrap();
    assert!(!output.status.success());
    let text = String::from_utf8_lossy(&output.stderr);
    assert!(text.contains("another server answers there"), "{text}");
    assert_eq!(first.ask("sleep")["sleep"], true);
    first.ended();
}

#[tokio::test]
async fn both_sockets_can_be_handed_down_and_outlive_the_server() {
    let space = Space::new("slimm-sleep-both").await;
    let http = UnixListener::bind(space.dir.join("http")).unwrap();
    let control = UnixListener::bind(space.socket()).unwrap();
    for _ in 0..2 {
        // Asked before anybody is there to answer; the answer means that the server is ready.
        let mut server = space.watch(space.command_with_both(&http, &control));
        let page = rig::get_from(UnixStream::connect(space.dir.join("http")), "/healthz");
        assert_eq!(page.join().unwrap().unwrap(), 200);
        rig::wait_until("the server sleeps", || {
            server.ask_with(&json!({"ask": "sleep", "quiet_ms": 0}))["sleep"] == true
        });
        assert_eq!(server.ended().code(), Some(0));
    }
    let mut twice = space.command_with_both(&http, &control);
    let twice = twice.env("SLIMM_CONTROL_SOCKET", space.socket()).status();
    assert!(!twice.unwrap().success(), "two ways to the same thing");
}
