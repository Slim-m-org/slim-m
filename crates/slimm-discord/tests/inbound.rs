// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The importer's readers take whatever Discord sends and lose nothing of it.

use serde_json::{Value, json};
use slimm_discord::inbound::{From, Message};
use slimm_discord::inbound_space::{Channel, Guild, Member, Place, Role, rights_without_a_place};

fn read(fields: Value) -> Message {
    let mut value = json!({ "id": "5", "channel_id": "2", "type": 0, "content": "hi",
        "author": { "id": "7", "username": "sam", "discriminator": "0" } });
    for (name, field) in fields.as_object().unwrap() {
        value[name] = field.clone();
    }
    Message::read(&value).unwrap()
}

#[test]
fn an_ordinary_message_keeps_nothing_extra() {
    let message =
        read(json!({ "nonce": "1", "tts": false, "flags": 0, "embeds": [], "mentions": [] }));
    assert_eq!(message.content, "hi");
    assert!(message.keep.is_empty(), "{:?}", message.keep);
    assert_eq!(message.author.unwrap().discriminator, None);
}

#[test]
fn every_field_may_be_missing_or_of_another_type() {
    assert!(Message::read(&json!({ "id": "5" })).is_some());
    let odd = json!({ "id": 5, "type": "x", "content": 3, "attachments": {}, "embeds": [1, null],
        "reactions": [{}], "poll": [], "message_reference": 1, "author": "nobody", "flags": "a",
        "sticker_items": [{}], "components": [[]], "edited_timestamp": 9, "thread": 1 });
    let message = Message::read(&odd).unwrap();
    assert_eq!((message.author, message.content.as_str()), (None, ""));
    assert!(Message::read(&json!({ "content": "no id" })).is_none());
}

#[test]
fn what_is_not_known_yet_is_kept() {
    let message = read(
        json!({ "from_the_future": { "a": 1 }, "tts": true, "actor": { "id": "7" }, "flags": 4 }),
    );
    assert_eq!(message.keep["from_the_future"], json!({ "a": 1 }));
    assert_eq!(message.keep["actor"], json!({ "id": "7" }));
    assert!(message.keep.get("tts").is_none());
    assert_eq!(message.keep["flags"], json!(4));
}

#[test]
fn a_reply_a_forward_and_a_thread_line_point_the_right_way() {
    let reply = read(
        json!({ "type": 19, "message_reference": { "message_id": "3" }, "referenced_message": null }),
    );
    assert_eq!(reply.reply_to.unwrap().0, 3);
    let forward = read(
        json!({ "content": "", "message_reference": { "type": 1, "message_id": "3", "channel_id": "2" },
        "message_snapshots": [{ "message": { "content": "older", "timestamp": "2020-01-01T00:00:00+00:00",
            "attachments": [{ "id": "8", "url": "https://x/a.png", "filename": "a.png" }] } }] }),
    );
    assert_eq!(forward.forward.unwrap().content, "older");
    assert_eq!((forward.files.len(), forward.reply_to), (1, None));
    let line =
        read(json!({ "type": 18, "content": "news", "message_reference": { "channel_id": "9" } }));
    assert_eq!(
        (line.thread.unwrap().0, line.content.as_str()),
        (9, "*started a thread: news*")
    );
    let start = read(json!({ "thread": { "id": "5" } }));
    assert_eq!(start.thread.unwrap().0, 5);
}

#[test]
fn files_stickers_and_voice_become_files() {
    let message = read(json!({
        "attachments": [
            { "id": "1", "url": "https://x/1", "filename": "SPOILER_a.png", "size": 9, "description": "a cat" },
            { "id": "2", "url": "https://x/2", "filename": "voice.ogg", "duration_secs": 1.5, "waveform": "AAEC" },
        ],
        "sticker_items": [
            { "id": "3", "name": "wave", "format_type": 1 }, { "id": "4", "name": "moves", "format_type": 3 },
        ],
    }));
    let names: Vec<_> = message.files.iter().map(|f| f.filename.as_str()).collect();
    assert_eq!(names, ["a.png", "voice.ogg", "wave.png"]);
    assert!(message.files[0].spoiler);
    let voice = message.files[1].voice.clone().unwrap();
    assert_eq!((voice.duration_ms, voice.waveform), (1500, vec![0, 1, 2]));
    assert_eq!(
        message.files[2].from,
        From::Sticker("stickers/3.png".into())
    );
    assert_eq!(message.keep["attachments"]["1"]["description"], "a cat");
    assert_eq!(message.keep["sticker_items"][1]["name"], "moves");
}

#[test]
fn a_plain_embed_fits_and_a_video_is_kept_whole() {
    let plain = read(
        json!({ "embeds": [{ "type": "rich", "title": "t", "color": 0,
        "fields": [{ "name": "a", "value": "b", "inline": true }] }] }),
    );
    assert!(plain.keep.is_empty());
    assert_eq!(
        (plain.cards[0].color, plain.cards[0].fields.len()),
        (Some(0), 1)
    );
    let video = read(
        json!({ "embeds": [{ "type": "gifv", "url": "https://g", "thumbnail": { "url": "https://g.png" },
        "video": { "url": "https://g.mp4" } }] }),
    );
    assert_eq!(video.cards[0].image.as_deref(), Some("https://g.png"));
    assert_eq!(video.keep["embeds"][0]["video"]["url"], "https://g.mp4");
}

#[test]
fn a_poll_keeps_its_votes_and_says_what_does_not_fit() {
    let message = read(
        json!({ "content": "", "poll": { "question": { "text": "Which?" }, "allow_multiselect": true,
        "expiry": "2020-01-01T00:00:00+00:00",
        "answers": [{ "answer_id": 1, "poll_media": { "text": "one", "emoji": { "id": null, "name": "🎉" } } },
            { "answer_id": 2, "poll_media": { "text": "two" } }],
        "results": { "answer_counts": [{ "id": 2, "count": 7 }] } } }),
    );
    let poll = message.poll.unwrap();
    assert_eq!(
        poll.options,
        [("🎉 one".to_owned(), 0), ("two".to_owned(), 7)]
    );
    assert!(poll.multiple);
    assert!(message.keep["poll"]["answers"][0]["poll_media"]["emoji"].is_object());
}

#[test]
fn components_give_their_text_and_links_and_stay_whole() {
    let message = read(
        json!({ "content": "", "flags": 1 << 15, "components": [{ "type": 17, "components": [
        { "type": 10, "content": "first" },
        { "type": 9, "components": [{ "type": 10, "content": "second" }] },
        { "type": 1, "components": [{ "type": 2, "style": 5, "label": "Docs", "url": "https://d" },
            { "type": 2, "style": 1, "custom_id": "x", "label": "Press" }] },
    ] }] }),
    );
    assert_eq!(message.content, "first\nsecond");
    assert_eq!(
        message.links,
        [[("Docs".to_owned(), "https://d".to_owned())]]
    );
    assert!(message.keep.contains_key("components") && !message.keep.contains_key("flags"));
}

#[test]
fn a_webhook_is_told_from_an_application_that_answers() {
    let hook = read(json!({ "webhook_id": "7" }));
    assert!(hook.author.unwrap().webhook);
    let answer = read(json!({ "webhook_id": "70", "type": 20 }));
    assert!(!answer.author.unwrap().webhook);
    // The number of many a bot is that of its application, and so of the webhook it answers with.
    for of_a_bot in [
        json!({ "webhook_id": "7", "type": 20 }),
        json!({ "webhook_id": "7", "type": 23 }),
        json!({ "webhook_id": "7", "interaction_metadata": { "id": "5" } }),
        json!({ "webhook_id": "7", "interaction": { "id": "5" } }),
    ] {
        assert!(!read(of_a_bot).author.unwrap().webhook);
    }
}

#[test]
fn every_kind_of_channel_has_a_place_or_none() {
    let place = |kind: i64| {
        Channel::read(&json!({ "id": "1", "type": kind }))
            .unwrap()
            .place
    };
    for (kind, expected) in [
        (0, Place::Text),
        (2, Place::Voice),
        (4, Place::Category),
        (5, Place::Text),
        (10, Place::Thread),
        (11, Place::Thread),
        (12, Place::Thread),
        (13, Place::Voice),
        (14, Place::None),
        (15, Place::Forum),
        (16, Place::Forum),
        (99, Place::None),
    ] {
        assert_eq!(place(kind), expected, "{kind}");
    }
}

#[test]
fn servers_roles_and_members_read_from_very_little() {
    assert_eq!(Guild::read(&json!({ "id": "1" })).unwrap().roles.len(), 0);
    let role = Role::read(&json!({ "id": "1", "permissions": "8", "color": 255 })).unwrap();
    assert_eq!((role.permissions, role.color), (8, Some(255)));
    let member =
        Member::read(&json!({ "user": { "id": "4" }, "roles": ["1", null], "mute": true }))
            .unwrap();
    assert_eq!((member.roles.len(), member.keep.len()), (1, 1));
    assert_eq!(
        rights_without_a_place(1 << 34 | 1 << 11),
        ["manage threads"]
    );
}

#[test]
fn a_sticker_that_is_no_picture_is_named_and_a_forwarded_one_comes_too() {
    let wave = json!({ "id": "9", "name": "wave *hi*", "format_type": 3 });
    let gif = json!({ "id": "8", "name": "dance", "format_type": 4 });
    let message = read(json!({ "sticker_items": [wave] }));
    assert_eq!(message.content, "hi\nSticker: wave \\*hi\\*");
    let alone = read(json!({ "content": "", "sticker_items": [wave] }));
    assert_eq!(alone.content, "Sticker: wave \\*hi\\*");
    let forward = read(
        json!({ "content": "", "message_reference": { "type": 1, "message_id": "3", "channel_id": "2" },
        "message_snapshots": [{ "message": { "content": "", "timestamp": "2020-01-01T00:00:00+00:00",
            "sticker_items": [gif, wave] } }] }),
    );
    let path = From::Sticker("stickers/8.gif".to_owned());
    assert_eq!(forward.files[0].from, path);
    assert_eq!(forward.forward.unwrap().content, "Sticker: wave \\*hi\\*");
}

#[test]
fn a_reaction_with_a_deleted_emoji_has_a_number_and_no_name() {
    let message =
        read(json!({ "reactions": [{ "emoji": { "id": "4", "name": null }, "count": 2 }] }));
    let reaction = &message.reactions[0];
    assert_eq!((reaction.emoji.unwrap().0, reaction.count), (4, 2));
}
