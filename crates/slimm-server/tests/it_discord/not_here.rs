// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Things of Discord's that this server has none of, and the line under a voice channel.

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use super::hidden::hide;
use super::world::{PLAIN, World, number};

const KEEPER: i64 = PLAIN | Permissions::MANAGE_CHANNELS.bits();

#[tokio::test]
async fn announcements_and_stages_are_refused_without_telling_of_hidden_channels() {
    let world = World::with("not-here", 0).await;
    world.give_everyone(KEEPER).await;
    let staff = world.app.create_channel("staff").await;
    hide(&world, &staff).await;
    let said = world.say(json!({"content": "news"})).await;
    let message = said["id"].as_str().unwrap();
    let hidden = number(&staff);
    for (channel, status, kind, stage) in [
        (world.general.as_str(), 400, 50024, 10067),
        (hidden.as_str(), 403, 50001, 50001),
    ] {
        let base = format!("/channels/{channel}");
        let crosspost = format!("{base}/messages/{message}/crosspost");
        world
            .refused(("POST", &crosspost), Value::Null, status, kind)
            .await;
        let target = json!({"webhook_channel_id": world.general});
        world
            .refused(("POST", &format!("{base}/followers")), target, status, kind)
            .await;
        let start = json!({"channel_id": channel, "topic": "Talk"});
        world
            .refused(("POST", "/stage-instances"), start, status, kind)
            .await;
        let path = format!("/stage-instances/{channel}");
        let status = if stage == 10067 { 404 } else { status };
        for method in ["GET", "DELETE"] {
            world
                .refused((method, &path), Value::Null, status, stage)
                .await;
        }
    }
}

#[tokio::test]
async fn a_voice_channels_status_is_its_topic() {
    let world = World::with("voice-status", KEEPER).await;
    let admin = &world.app.admin.token;
    let room = json!({"name": "Lounge", "kind": "voice"});
    let room = world.native(admin, "POST", "/channels", room).await;
    let uuid = room["id"].as_str().unwrap();
    let path = format!("/channels/{}/voice-status", number(uuid));
    for (status, topic) in [
        (json!("Playing\ncards"), json!("Playing cards")),
        (Value::Null, Value::Null),
    ] {
        world.ok("PUT", &path, json!({"status": status})).await;
        let all = world.native(admin, "GET", "/channels", Value::Null).await;
        let mut all = all.as_array().unwrap().iter();
        assert_eq!(all.find(|one| one["id"] == uuid).unwrap()["topic"], topic);
    }
    let long = json!({"status": "x".repeat(501)});
    world.refused(("PUT", &path), long, 400, 50035).await;
    let text = format!("/channels/{}/voice-status", world.general);
    world
        .refused(("PUT", &text), json!({"status": "x"}), 400, 50024)
        .await;
    let world = World::with("voice-status-right", PLAIN).await;
    let text = format!("/channels/{}/voice-status", world.general);
    world
        .refused(("PUT", &text), json!({"status": "x"}), 403, 50013)
        .await;
}
