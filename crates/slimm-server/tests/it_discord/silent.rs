// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A message that a bot written for Discord sends without notifications, or with nobody allowed to
//! be mentioned, does not mention those in its thread either.

use serde_json::json;

use super::channel_edit::at;
use super::world::World;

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
        let page = world
            .member_reads(&format!("/channels/{native}/messages"))
            .await;
        let newest = page.as_array().unwrap().iter();
        let newest = newest.max_by_key(|one| one["seq"].as_i64()).unwrap();
        assert_eq!(newest["mentions_me"], mentions, "{extra}");
    }
}
