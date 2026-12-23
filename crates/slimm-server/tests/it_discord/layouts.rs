// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Messages laid out with the newer components, read back as strict libraries want them.

use serde_json::{Value, json};

use super::description::is_a;
use super::world::World;

/// The keys Discord sends without a value here; every other one it leaves out.
const NULLABLE: [&str; 4] = ["accent_color", "description", "name", "size"];

fn nulls(at: &str, value: &Value, found: &mut Vec<String>) {
    match value {
        Value::Object(parts) => {
            for (key, part) in parts {
                match part.is_null() && !NULLABLE.contains(&key.as_str()) {
                    true => found.push(format!("{at}.{key}")),
                    false => nulls(&format!("{at}.{key}"), part, found),
                }
            }
        }
        Value::Array(parts) => {
            for (index, part) in parts.iter().enumerate() {
                nulls(&format!("{at}[{index}]"), part, found);
            }
        }
        _ => {}
    }
}

/// Holds each piece against its own description, since that of a whole message takes any piece
/// with a number.
fn pieces(component: &Value) {
    let kind = match component["type"].as_u64().unwrap() {
        1 => "ActionRow",
        2 => "Button",
        3 => "StringSelect",
        9 => "Section",
        10 => "TextDisplay",
        11 => "Thumbnail",
        12 => "MediaGallery",
        14 => "Separator",
        17 => "Container",
        other => panic!("{other} is not in the message"),
    };
    is_a(&format!("{kind}ComponentResponse"), component);
    let inside = component["components"].as_array().into_iter().flatten();
    inside.chain(component.get("accessory")).for_each(pieces);
}

/// Every piece, with each key a library may leave empty left empty.
fn layout() -> Value {
    let empty = json!({"proxy_url": null, "width": null, "height": null, "content_type": null});
    let media = |url: &str| {
        let mut media = empty.clone();
        media["url"] = url.into();
        media
    };
    let button = |id: &str| {
        json!({"type": 2, "style": 2, "custom_id": id, "id": null, "label": null, "disabled": null,
        "url": null, "sku_id": null, "emoji": {"id": null, "name": "\u{2705}", "animated": null}})
    };
    let menu = json!({"type": 3, "custom_id": "pick", "placeholder": null, "min_values": null,
        "max_values": null, "disabled": null, "required": null,
        "options": [{"label": "a", "value": "a", "description": null, "default": null,
            "emoji": {"id": null, "name": "\u{2705}"}}]});
    json!({"flags": 1 << 15, "components": [
        {"type": 17, "id": null, "accent_color": null, "spoiler": null, "components": [
            {"type": 10, "id": null, "content": "# Card"},
            {"type": 9, "components": [{"type": 10, "content": "beside"}],
             "accessory": {"type": 11, "media": media("https://example.org/a.png"),
                 "description": null, "spoiler": null}},
            {"type": 14, "spacing": null, "divider": null},
            {"type": 12, "items": [{"media": media("https://example.org/b.png"),
                 "description": null, "spoiler": null}]},
            {"type": 1, "components": [button("go")]},
            {"type": 1, "components": [menu]},
        ]},
        {"type": 9, "components": [{"type": 10, "content": "press"}], "accessory": button("beside")},
    ]})
}

#[tokio::test]
async fn a_key_the_bot_left_empty_does_not_come_back() {
    let world = World::start("layout-nulls").await;
    // Each answer is also held against the published description.
    let sent = world.say(layout()).await;
    let path = format!(
        "/channels/{}/messages/{}",
        world.general,
        sent["id"].as_str().unwrap()
    );
    let edited = world.ok("PATCH", &path, layout()).await;
    for message in [&sent, &edited, &world.get(&path).await] {
        let mut found = Vec::new();
        nulls("components", &message["components"], &mut found);
        assert_eq!(found, [""; 0], "{}", message["components"]);
        message["components"]
            .as_array()
            .unwrap()
            .iter()
            .for_each(pieces);
        let card = &message["components"][0];
        assert_eq!(card.get("accent_color"), Some(&Value::Null));
        assert_eq!(card["components"][1]["accessory"]["spoiler"], false);
        assert_eq!(card["components"][2]["spacing"], 1);
        assert_eq!(
            card["components"][3]["items"][0]["media"]["url"],
            "https://example.org/b.png"
        );
    }
}

#[tokio::test]
async fn an_old_buttons_emoji_has_no_empty_number() {
    let world = World::start("layout-old").await;
    let button = json!({"type": 2, "style": 1, "custom_id": "a", "label": "x",
        "emoji": {"id": null, "name": "\u{2705}"}});
    let sent = world
        .say(json!({"content": "x", "components": [{"type": 1, "components": [button]}]}))
        .await;
    pieces(&sent["components"][0]);
    let emoji = &sent["components"][0]["components"][0]["emoji"];
    assert_eq!(emoji, &json!({"name": "\u{2705}"}));
}

#[tokio::test]
async fn a_time_that_says_nothing_is_left_out_and_any_other_number_is_refused() {
    let world = World::start("embed-times").await;
    let embed = |time: &Value| json!({"embeds": [{"title": "t", "timestamp": time}]});
    for nothing in [json!(0), json!(""), Value::Null, json!(false)] {
        let sent = world.say(embed(&nothing)).await;
        let back = sent["embeds"][0].as_object().unwrap();
        assert!(!back.contains_key("timestamp"), "{nothing}: {sent}");
    }
    let path = format!("/channels/{}/messages", world.general);
    for wrong in [
        json!(5),
        json!(1_700_000_000_000_i64),
        json!(1.5),
        json!(true),
    ] {
        world
            .refused(("POST", &path), embed(&wrong), 400, 50035)
            .await;
    }
}
