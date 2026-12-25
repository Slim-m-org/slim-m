// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A running copy from Discord keeps its Space awake, also while Discord is out of reach.

use std::time::Duration;

use serde_json::{Value, json};
use slimm_fake_discord::rest::TOKEN;
use slimm_fake_discord::{Fake, Limits, Spec, World, serve};

use super::rig::{self, Server, Space};

/// The server's owner types the code and presses the button.
async fn agree(fake: &Fake, code: &str) {
    let owner = fake.owner();
    for _ in 0..200 {
        if let Some(answer) = fake.command(owner, "start", Some(code)).await {
            let button = &answer["data"]["components"][0]["components"][0]["custom_id"];
            fake.press(owner, button.as_str().unwrap()).await.unwrap();
            return;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("the bot never answered");
}

async fn import_of(space: &Space, token: &str) -> Value {
    let (_, shown) = rig::call(space, "GET", "/discord-import", token, None).await;
    shown["import"].clone()
}

fn ask_in_a_hurry(server: &mut Server) -> Value {
    server.ask_with(&json!({"ask": "sleep", "quiet_ms": 0}))
}

fn is_kept_by_the_copy(verdict: &Value) -> bool {
    let because = verdict["because"].as_array();
    verdict["sleep"] == false && because.unwrap().contains(&json!("discord_import"))
}

#[tokio::test(flavor = "multi_thread")]
async fn a_running_copy_is_not_slept_on() {
    let spec = Spec {
        messages: 2500,
        people: 80,
        ..Spec::default()
    };
    let limits = Limits {
        off: true,
        ..Limits::default()
    };
    let (base, fake) = serve(World::new(spec), limits, 3600).await.unwrap();
    let (api, cdn) = (format!("{base}/api/v10"), format!("{base}/cdn"));
    let within_reach = [
        ("SLIMM_DISCORD_API_URL", api.as_str()),
        ("SLIMM_DISCORD_CDN_URL", cdn.as_str()),
    ];
    let out_of_reach = [
        ("SLIMM_DISCORD_API_URL", "http://127.0.0.1:9"),
        ("SLIMM_DISCORD_CDN_URL", "http://127.0.0.1:9"),
    ];
    let space = Space::new("slimm-sleep-copy").await;
    let token = space.session_of("root").await;
    let mut server = space.start_with(&within_reach);
    let body = json!({ "token": TOKEN });
    let (status, begun) = rig::call(&space, "POST", "/discord-import", &token, Some(body)).await;
    assert_eq!(status, 201, "{begun}");
    agree(&fake, begun["code"].as_str().unwrap()).await;
    while import_of(&space, &token).await["state"] != "ready" {
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    fake.faults().change(|plan| plan.latency_ms = 100);
    let start = json!({});
    let (status, _) = rig::call(&space, "POST", "/discord-import/start", &token, Some(start)).await;
    assert_eq!(status, 200);
    let verdict = ask_in_a_hurry(&mut server);
    assert!(is_kept_by_the_copy(&verdict), "{verdict}");

    server.kill();
    let mut server = space.start_with(&out_of_reach);
    let verdict = ask_in_a_hurry(&mut server);
    assert!(is_kept_by_the_copy(&verdict), "{verdict}");

    server.kill();
    fake.faults().change(|plan| plan.latency_ms = 20);
    let mut server = space.start_with(&within_reach);
    let mut refusals = 0;
    rig::wait_until("it sleeps once the copy is done", || {
        let verdict = ask_in_a_hurry(&mut server);
        refusals += usize::from(is_kept_by_the_copy(&verdict));
        verdict["sleep"] == true
    });
    server.ended();
    assert!(refusals > 0);
    let done = "SELECT COUNT(*) FROM discord_imports WHERE state = 'done'";
    assert_eq!(space.number(done).await, 1);
}
