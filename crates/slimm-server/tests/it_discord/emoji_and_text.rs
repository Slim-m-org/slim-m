// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Mentions and emoji, there and back.

use serde_json::json;

use super::world::World;

#[tokio::test]
async fn shortcodes_and_emoji_in_labels_show_as_emoji() {
    let world = World::start("emoji").await;
    let row = json!({"type": 1, "components": [
        {"type": 2, "style": 1, "label": "Hit :fire:", "custom_id": "a", "emoji": {"name": "\u{1F3B2}"}}]});
    let embed = json!({"title": ":tada: Won", "description": "a :nosuchthing: b"});
    let sent = world
        .say(json!({"content": ":wave: hi", "embeds": [embed], "components": [row]}))
        .await;
    let native = world
        .member_reads(&format!("/channels/{}/messages", world.general_uuid))
        .await;
    let shown = &native[0];
    assert_eq!(shown["content"], "\u{1F44B} hi");
    assert_eq!(shown["embeds"][0]["title"], "\u{1F389} Won");
    assert_eq!(shown["embeds"][0]["description"], "a :nosuchthing: b");
    let label = shown["components"].to_string();
    assert!(
        label.contains("\u{1F3B2}") && label.contains("\u{1F525}"),
        "{label}"
    );
    let back = &sent["components"][0]["components"][0];
    assert_eq!(
        back["emoji"]["name"], "\u{1F3B2}",
        "a bot reads back what it sent"
    );
}

#[tokio::test]
async fn mentions_are_names_for_people_and_numbers_for_bots() {
    let world = World::start("mentions").await;
    let number = world.member_number();
    let text = format!(
        "hey <@{number}> see <#{}> at <t:1700000000:R>",
        world.general
    );
    let sent = world.say(json!({"content": text})).await;
    assert_eq!(sent["mentions"][0]["id"], number);
    let native = world
        .member_reads(&format!("/channels/{}/messages", world.general_uuid))
        .await;
    let shown = native[0]["content"].as_str().unwrap();
    assert!(shown.starts_with("hey @member see "), "{shown}");
    assert!(!shown.contains(&number), "{shown}");
    assert!(
        sent["content"]
            .as_str()
            .unwrap()
            .contains(&format!("<@{number}>"))
    );
}
