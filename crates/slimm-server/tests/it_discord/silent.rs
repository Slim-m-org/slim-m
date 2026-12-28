// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A message that a bot written for Discord sends without notifications, or with nobody allowed to
//! be mentioned, does not mention those in its thread either.

use serde_json::json;

use super::channel_edit::at;
use super::world::World;

impl World {
    /// Whether the newest message in the channel mentions the member.
    async fn newest_mentions_member(&self, channel: &str) -> bool {
        let path = format!("/channels/{channel}/messages");
        let page = self.member_reads(&path).await;
        let newest = page.as_array().unwrap().iter();
        let newest = newest.max_by_key(|one| one["seq"].as_i64()).unwrap();
        newest["mentions_me"] == true
    }
}

#[tokio::test]
async fn a_silent_poll_does_not_either() {
    let world = World::start("silent-poll").await;
    let (_, thread) = world.thread_on_message("Case").await;
    assert!(world.member_writes_in(&thread).await.is_success());
    let native = world.native_thread(&thread).await;
    for (flags, mentions) in [(0, true), (1 << 12, false)] {
        let poll = json!({"question": {"text": "Lunch?"}, "duration": 2, "answers": [
            {"poll_media": {"text": "Pizza"}}, {"poll_media": {"text": "Soup"}}]});
        let path = format!("{}/messages", at(&thread));
        world
            .ok("POST", &path, json!({"flags": flags, "poll": poll}))
            .await;
        assert_eq!(world.newest_mentions_member(&native).await, mentions);
    }
}

#[tokio::test]
async fn a_silent_message_does_not_mention_those_in_the_thread() {
    let world = World::start("silent").await;
    let (_, thread) = world.thread_on_message("Case").await;
    assert!(world.member_writes_in(&thread).await.is_success());
    let native = world.native_thread(&thread).await;
    for (extra, mentions) in [
        (json!({}), true),
        (json!({"flags": 1 << 12}), false),
        (json!({"allowed_mentions": {"parse": []}}), false),
        (json!({"allowed_mentions": {"parse": ["users"]}}), true),
        (
            json!({"allowed_mentions": {"parse": [], "replied_user": true}}),
            true,
        ),
    ] {
        let mut body = json!({"content": "done"});
        let more = extra.as_object().unwrap().clone();
        body.as_object_mut().unwrap().extend(more);
        let path = format!("{}/messages", at(&thread));
        world.ok("POST", &path, body).await;
        let newest = world.newest_mentions_member(&native).await;
        assert_eq!(newest, mentions, "{extra}");
    }
}
