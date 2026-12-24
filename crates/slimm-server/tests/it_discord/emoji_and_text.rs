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
    assert!(shown.ends_with("at <t:1700000000:R>"), "{shown}");
    assert!(
        sent["content"]
            .as_str()
            .unwrap()
            .contains(&format!("<@{number}>"))
    );
}

/// In every place a bot can write one, for the app and back to the bot. `100` is an emoji's name.
#[tokio::test]
async fn a_time_stays_a_time_everywhere() {
    let world = World::start("times").await;
    let time = "<t:100:R>";
    let native = async || {
        let path = format!("/channels/{}/messages", world.general_uuid);
        world.member_reads(&path).await[0].clone()
    };
    let embed = json!({"title": time, "description": time, "author": {"name": time},
        "footer": {"text": time}, "fields": [{"name": time, "value": time}]});
    let menu = json!({"type": 3, "custom_id": "m", "placeholder": time,
        "options": [{"label": time, "value": "1", "description": time}]});
    let button = json!({"type": 2, "style": 1, "custom_id": "b", "label": time});
    let rows = json!([{"type": 1, "components": [menu]}, {"type": 1, "components": [button]}]);
    let sent = world
        .say(json!({"content": time, "embeds": [embed], "components": rows}))
        .await;
    assert_eq!(sent["content"], time);
    let back = &sent["embeds"][0];
    for text in [
        &back["title"],
        &back["description"],
        &back["author"]["name"],
    ] {
        assert_eq!(text, time);
    }
    assert_eq!(
        (&back["footer"]["text"], &back["fields"][0]["value"]),
        (&json!(time), &json!(time))
    );
    let parts = sent["components"].to_string();
    assert_eq!(parts.matches(time).count(), 4, "{parts}");
    let shown = native().await;
    let texts = [&shown["content"], &shown["embeds"], &shown["components"]]
        .map(serde_json::Value::to_string);
    let counts = texts.each_ref().map(|part| part.matches(time).count());
    assert_eq!(counts, [1, 6, 4], "{texts:?}");

    let poll = json!({"question": {"text": time}, "answers": [
        {"poll_media": {"text": time}}, {"poll_media": {"text": "no"}}]});
    let sent = world.say(json!({"poll": poll})).await;
    assert_eq!(sent["poll"]["question"]["text"], time);
    assert_eq!(sent["poll"]["answers"][0]["poll_media"]["text"], time);
    let shown = native().await["poll"].to_string();
    assert_eq!(shown.matches(time).count(), 2, "{shown}");

    let layout = json!([{"type": 17, "components": [{"type": 10, "content": time}]}]);
    let sent = world
        .say(json!({"flags": 1 << 15, "components": layout}))
        .await;
    assert_eq!(sent["components"][0]["components"][0]["content"], time);
    assert_eq!(native().await["content"], time);
}

/// `"0"` beside a Unicode emoji, as some libraries write it, in each place that takes one.
#[tokio::test]
async fn an_emoji_with_the_id_0_is_the_character() {
    let world = World::start("emoji-0").await;
    let mark = "\u{1F355}";
    let emoji = json!({"id": "0", "name": mark});
    let menu = json!({"type": 3, "custom_id": "m",
        "options": [{"label": "Pizza", "value": "1", "emoji": emoji}]});
    let sent = world
        .say(json!({"content": "x", "components": [{"type": 1, "components": [menu]}]}))
        .await;
    let back = &sent["components"][0]["components"][0]["options"][0]["emoji"];
    assert_eq!(back, &json!({"name": mark}));
    let path = format!("/channels/{}/messages", world.general_uuid);
    let shown = world.member_reads(&path).await[0]["components"].to_string();
    assert!(shown.contains(&format!("{mark} Pizza")), "{shown}");

    let place = format!(
        "/channels/{}/messages/{}",
        world.general,
        sent["id"].as_str().unwrap()
    );
    let react = format!("{place}/reactions/%F0%9F%8D%95:0/@me");
    let reply = world.call("PUT", &react, serde_json::Value::Null).await;
    assert_eq!(reply.status, 204, "{}", reply.body);
    assert_eq!(
        world.get(&place).await["reactions"][0]["emoji"]["name"],
        mark
    );

    let poll = json!({"question": {"text": "Lunch?"}, "answers": [
        {"poll_media": {"text": "Pizza", "emoji": emoji}}, {"poll_media": {"text": "Soup"}}]});
    world.say(json!({"poll": poll})).await;
    let shown = world.member_reads(&path).await;
    assert_eq!(
        shown[0]["poll"]["options"][0]["label"],
        format!("{mark} Pizza")
    );
}

/// The app draws a layout from a field of its own, not from the flat text.
#[tokio::test]
async fn a_layout_keeps_its_times_and_an_emoji_with_the_id_0() {
    let world = World::start("layout-times").await;
    let button = json!({"type": 2, "style": 1, "custom_id": "b", "label": "Pizza <t:100:R>",
        "emoji": {"id": "0", "name": "\u{1F355}"}});
    let layout = json!([{"type": 10, "content": "ends <t:100:R>"},
        {"type": 1, "components": [button]}]);
    world
        .say(json!({"flags": 1 << 15, "components": layout}))
        .await;
    let path = format!("/channels/{}/messages", world.general_uuid);
    let shown = world.member_reads(&path).await[0]["layout"].to_string();
    assert!(shown.contains("ends <t:100:R>"), "{shown}");
    assert!(shown.contains("\u{1F355} Pizza <t:100:R>"), "{shown}");
}
