// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An encrypted call: the server stays while it runs, also when it has just started again and none
//! of the apps in it has shown up yet, and sleeps once everybody has left.

use serde_json::{Value, json};

use super::rig::{self, Server, Space};

const WITH_CALLS: [(&str, &str); 4] = [
    // Nobody answers there; only the apps would connect to it.
    ("SLIMM_LIVEKIT_URL", "ws://127.0.0.1:9"),
    ("SLIMM_LIVEKIT_API_KEY", "key"),
    (
        "SLIMM_LIVEKIT_API_SECRET",
        "a-secret-at-least-32-chars-long!",
    ),
    ("SLIMM_ENCRYPTED_CALLS", "direct"),
];

/// Asked by somebody in the greatest hurry, who would hold the app sockets.
fn stays_for_the_call(server: &mut Server) {
    let asked = json!({"ask": "sleep", "park": true, "quiet_ms": 0});
    rig::wait_until("no request is left", || {
        server.ask("status")["connections"] == 0
    });
    let verdict = server.ask_with(&asked);
    assert_eq!(verdict["sleep"], false);
    assert_eq!(verdict["because"], json!(["calls"]));
}

async fn beats(space: &Space, method: &str, dm: &str, token: &str) {
    let path = format!("/channels/{dm}/voice/heartbeat");
    let (status, body) = rig::call(space, method, &path, token, None).await;
    assert_eq!(status, 204, "{body}");
}

#[tokio::test]
async fn an_encrypted_call_keeps_the_server_awake_until_everybody_left() {
    let space = Space::new("slimm-sleep-encrypted-call").await;
    let (_, ann) = space.add_person("ann").await;
    let (ben_id, ben) = space.add_person("ben").await;
    let mut server = space.start_with(&WITH_CALLS);
    let (_, dm) = rig::call(&space, "POST", &format!("/dms/{ben_id}"), &ann, None).await;
    let dm = dm["channel_id"].as_str().unwrap();
    let join = format!("/channels/{dm}/voice/token?encryption=1");
    for token in [&ann, &ben] {
        let (status, body) = rig::call(&space, "POST", &join, token, Some(Value::Null)).await;
        assert_eq!(status, 200, "{body}");
        assert_eq!(body["call"]["encrypted"], true);
        beats(&space, "POST", dm, token).await;
    }
    stays_for_the_call(&mut server);

    // The next server knows the call from its database and nobody in it.
    server.kill();
    let mut server = space.start_with(&WITH_CALLS);
    stays_for_the_call(&mut server);
    for token in [&ann, &ben] {
        beats(&space, "POST", dm, token).await;
    }
    stays_for_the_call(&mut server);

    beats(&space, "DELETE", dm, &ann).await;
    stays_for_the_call(&mut server);
    beats(&space, "DELETE", dm, &ben).await;
    rig::wait_until("the server sleeps after the call", || {
        server.ask_with(&json!({"ask": "sleep", "quiet_ms": 0}))["sleep"] == true
    });
    server.ended();
}
