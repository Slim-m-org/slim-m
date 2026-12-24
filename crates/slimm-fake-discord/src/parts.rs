// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What hangs off a message: files, embeds, reactions, polls, stickers, buttons.

use serde_json::{Value, json};

use crate::cdn;
use crate::seed::{iso, mix, ms_of, snowflake};
use crate::text::word;
use crate::world::World;

const EMOJI: [&str; 6] = ["👍", "❤️", "😂", "🎉", "👀", "🇩🇪"];

pub fn attachments(world: &World, base: &str, channel: u64, message: u64, roll: u64) -> Value {
    let count = if roll.is_multiple_of(9) {
        1 + (roll >> 4) % 10
    } else {
        1
    };
    let made: Vec<Value> = (0..count)
        .map(|at| attachment(world, base, channel, message, roll.wrapping_add(at * 7)))
        .collect();
    json!(made)
}

fn attachment(world: &World, base: &str, channel: u64, message: u64, roll: u64) -> Value {
    let id = snowflake(ms_of(message), mix(&[world.spec.seed, 40, message, roll]));
    let (filename, kind) = match roll % 6 {
        0 => ("notes.txt".to_owned(), "text/plain; charset=utf-8"),
        1 => (format!("SPOILER_{}.png", word(roll)), "image/png"),
        2 => ("слишком длинное имя файла 🎉.png".to_owned(), "image/png"),
        3 => ("setup.exe".to_owned(), "application/x-msdownload"),
        _ => (format!("{}.png", word(roll)), "image/png"),
    };
    let size = cdn::file_bytes(id, &filename).len();
    let mut value = json!({
        "id": id.to_string(),
        "filename": filename,
        "size": size,
        "url": cdn::signed(base, &format!("attachments/{channel}/{id}/{}", cdn::escape(&filename))),
        "proxy_url": cdn::signed(base, &format!("proxy/attachments/{channel}/{id}/{}", cdn::escape(&filename))),
        "content_type": kind,
        "content_scan_version": 1,
    });
    if kind == "image/png" {
        value["width"] = json!(cdn::SIDE);
        value["height"] = json!(cdn::SIDE);
        value["placeholder"] = json!("aabb");
        value["placeholder_version"] = json!(1);
    }
    if roll.is_multiple_of(4) {
        value["description"] = json!(format!("alt text about {}", word(roll >> 3)));
    }
    value
}

pub fn voice_message(world: &World, base: &str, channel: u64, message: u64) -> Value {
    let id = snowflake(ms_of(message), mix(&[world.spec.seed, 41, message]));
    json!([{
        "id": id.to_string(),
        "filename": "voice-message.ogg",
        "size": cdn::file_bytes(id, "voice-message.ogg").len(),
        "url": cdn::signed(base, &format!("attachments/{channel}/{id}/voice-message.ogg")),
        "proxy_url": cdn::signed(base, &format!("proxy/attachments/{channel}/{id}/voice-message.ogg")),
        "content_type": "audio/ogg",
        "duration_secs": 3.5,
        "waveform": "AAUKDxQZHiMoLTI3PEFGS1BVWl9kaW5zeH2Ch4yRlpugpaqvtLm+w8jN0tfc4ebr8PX6",
    }])
}

pub fn embeds(roll: u64) -> Value {
    let mut rich = json!({
        "type": "rich",
        "title": format!("Report on {}", word(roll)),
        "description": format!("A **{}** with [a link](https://example.com)", word(roll >> 4)),
        "url": "https://example.com/report",
        "color": roll % 0xff_ffff,
        "timestamp": "2020-01-02T03:04:05.000000+00:00",
        "footer": { "text": "made up", "icon_url": "https://example.com/i.png" },
        "author": { "name": "Reporter", "url": "https://example.com/r", "icon_url": "https://example.com/a.png" },
        "image": { "url": "https://example.com/big.png", "width": 640, "height": 480 },
        "thumbnail": { "url": "https://example.com/small.png", "width": 64, "height": 64 },
        "fields": [],
    });
    let fields: Vec<Value> = (0..roll % 26)
        .map(|n| json!({ "name": format!("field {n}"), "value": word(roll + n), "inline": n % 2 == 0 }))
        .collect();
    rich["fields"] = json!(fields);
    if roll.is_multiple_of(3) {
        let video = json!({
            "type": "video",
            "url": "https://video.example.com/watch",
            "title": "A video",
            "provider": { "name": "Videos", "url": "https://video.example.com" },
            "video": { "url": "https://video.example.com/embed", "width": 1280, "height": 720 },
        });
        return json!([rich, video]);
    }
    json!([rich])
}

pub fn reactions(world: &World, roll: u64) -> Value {
    let kinds = 1 + roll % 4;
    let made: Vec<Value> = (0..kinds)
        .map(|n| {
            let count = 1 + mix(&[roll, n]) % 40;
            let emoji = if n == 3 {
                let at = (roll >> 9) as usize % world.emoji.len();
                json!({ "id": world.emoji[at].to_string(), "name": emoji_name(at), "animated": false })
            } else {
                json!({ "id": null, "name": EMOJI[(roll >> 3) as usize % 2 + n as usize] })
            };
            json!({
                "emoji": emoji,
                "count": count,
                "count_details": { "burst": count / 9, "normal": count - count / 9 },
                "burst_colors": [],
                "me": false,
                "me_burst": false,
            })
        })
        .collect();
    json!(made)
}

/// Two emoji share a name, as Discord allows.
pub fn emoji_name(at: usize) -> String {
    match at {
        7 => "party_6".to_owned(),
        8 => "smile".to_owned(),
        _ => format!("Party_{at}"),
    }
}

pub fn poll(message: u64, roll: u64) -> Value {
    let answers = 2 + roll % 9;
    let options: Vec<Value> = (1..=answers)
        .map(|n| {
            let mut media = json!({ "text": format!("{} {n}", word(roll + n)) });
            if n % 3 == 0 {
                media["emoji"] = json!({ "id": null, "name": "🎉" });
            }
            json!({ "answer_id": n, "poll_media": media })
        })
        .collect();
    let counts: Vec<Value> = (1..answers)
        .map(|n| json!({ "id": n, "count": mix(&[roll, n]) % 30, "me_voted": false }))
        .collect();
    json!({
        "question": { "text": format!("Which {}?", word(roll)) },
        "answers": options,
        "expiry": iso(ms_of(message) + 86_400_000),
        "allow_multiselect": roll.is_multiple_of(4),
        "layout_type": 1,
        "results": { "is_finalized": true, "answer_counts": counts },
    })
}

pub fn components() -> Value {
    json!([{ "type": 1, "id": 1, "components": [
        { "type": 2, "id": 2, "style": 1, "label": "Accept", "custom_id": "accept" },
        { "type": 2, "id": 3, "style": 5, "label": "Open", "url": "https://example.com" },
    ] }, { "type": 1, "id": 4, "components": [
        { "type": 3, "id": 5, "custom_id": "pick", "placeholder": "Pick one", "min_values": 1, "max_values": 1,
          "options": [{ "label": "One", "value": "1" }, { "label": "Two", "value": "2", "description": "the second" }] },
    ] }])
}

/// The newer layout, where the text is inside the components and `content` is empty.
pub fn components_v2(roll: u64) -> Value {
    json!([{ "type": 17, "id": 1, "accent_color": 0x33_66_99, "components": [
        { "type": 10, "id": 2, "content": format!("## {} notes", word(roll)) },
        { "type": 14, "id": 3, "divider": true, "spacing": 1 },
        { "type": 9, "id": 4, "components": [{ "type": 10, "id": 5, "content": "More text here" }],
          "accessory": { "type": 2, "id": 6, "style": 5, "label": "Docs", "url": "https://example.com" } },
    ] }])
}
