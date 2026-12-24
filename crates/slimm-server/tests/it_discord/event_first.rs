// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot that makes or deletes something has the event on its connection when it has the answer.

use std::time::Duration;

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use super::socket::{EVERYTHING, Live};
use super::world::{PLAIN, World};

/// Long enough to read what has arrived, and too short for a change of forty channels.
const ARRIVED: Duration = Duration::from_millis(2);

#[tokio::test]
async fn the_event_is_there_before_the_answer() {
    let rights = Permissions::MANAGE_ROLES.union(Permissions::MANAGE_CHANNELS);
    let world = World::with("event-first", PLAIN | rights.bits()).await;
    for at in 0..40 {
        let name = format!("room {at}");
        let store = &world.app.store;
        store.create_channel(&name, "text").await.unwrap();
    }
    let mut live = Live::start(&world, EVERYTHING).await;
    let guild = format!("/guilds/{}", world.guild);
    let general = format!("/channels/{}", world.general);
    let places = format!("{guild}/channels");
    let roles = format!("{guild}/roles");
    let messages = format!("{general}/messages");
    let threads = format!("{general}/threads");
    let named = json!({"name": "new"});
    let public = json!({"name": "new", "type": 11});
    for (path, body, [made, gone]) in [
        (&places, &named, ["CHANNEL_CREATE", "CHANNEL_DELETE"]),
        (&threads, &public, ["THREAD_CREATE", "THREAD_DELETE"]),
        (&roles, &named, ["GUILD_ROLE_CREATE", "GUILD_ROLE_DELETE"]),
        (
            &messages,
            &json!({"content": "hi"}),
            ["MESSAGE_CREATE", "MESSAGE_DELETE"],
        ),
    ] {
        let one = world.ok("POST", path, body.clone()).await;
        arrived(&mut live, made).await;
        let id = one["id"].as_str().unwrap();
        let address = match made {
            "CHANNEL_CREATE" | "THREAD_CREATE" => format!("/channels/{id}"),
            _ => format!("{path}/{id}"),
        };
        world.ok("DELETE", &address, Value::Null).await;
        arrived(&mut live, gone).await;
    }
}

async fn arrived(live: &mut Live, name: &str) {
    let next = tokio::time::timeout(ARRIVED, live.next(name)).await;
    assert!(next.is_ok(), "{name} came after the answer");
}
