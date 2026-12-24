// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a bot can forward.

use serde_json::{Value, json};

use super::world::World;

fn forward(world: &World, message: &Value) -> Value {
    json!({"message_reference": {"type": 1, "message_id": message["id"],
        "channel_id": world.general, "fail_if_not_exists": false}})
}

#[tokio::test]
async fn a_forward_that_would_show_nothing_is_refused() {
    let world = World::start("forward-empty").await;
    let place = format!("/channels/{}/messages", world.general);
    let poll = json!({"question": {"text": "Lunch?"}, "duration": 2,
        "answers": [{"poll_media": {"text": "Pizza"}}, {"poll_media": {"text": "Soup"}}]});
    for sent in [
        json!({"poll": poll}),
        json!({"content": "hungry", "poll": poll}),
        json!({"embeds": [{"title": "A card"}]}),
    ] {
        let sent = world.say(sent).await;
        let said = world
            .refused(("POST", &place), forward(&world, &sent), 400, 50035)
            .await;
        let code = &said["errors"]["_errors"][0]["code"];
        assert_eq!(code, "FORWARD_CONTAINS_UNSUPPORTED_CONTENT");
    }
}

#[tokio::test]
async fn a_forward_takes_words_and_files_along() {
    let world = World::start("forward-files").await;
    let said = world.say(json!({"content": "hello"})).await;
    let passed_on = world.say(forward(&world, &said)).await;
    let shown = &passed_on["message_snapshots"][0]["message"]["content"];
    assert_eq!(shown, "hello");

    let place = format!("/channels/{}/messages", world.general);
    let file = [("files[0]", "notes.txt", "one")];
    let with_file = world.form(("POST", &place), json!({}), &file).await.body;
    let passed_on = world.say(forward(&world, &with_file)).await;
    assert_eq!(passed_on["attachments"][0]["filename"], "notes.txt");
}
