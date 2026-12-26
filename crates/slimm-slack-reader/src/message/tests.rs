// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use super::*;
use crate::words::Named;

fn names() -> Names {
    Names {
        people: [(
            "U1".to_owned(),
            Named {
                number: Snowflake(11),
                name: "Ann".to_owned(),
            },
        )]
        .into(),
        ..Names::default()
    }
}

fn one(value: Value) -> Said {
    let (mut said, _) = read(&value, "C1", &names()).unwrap();
    assert_eq!(said.len(), 1);
    said.remove(0)
}

#[test]
fn a_message_brings_everything_beside_its_words() {
    let said = one(
        json!({ "type": "message", "user": "U1", "ts": "1500000000.000100", "text": "hi",
        "edited": { "user": "U1", "ts": "1500000060.000000" }, "pinned_to": ["C1"],
        "reactions": [{ "name": "+1::skin-tone-2", "users": ["U1"], "count": 3 },
                      { "name": "Blob", "users": ["U1"], "count": 1 }],
        "files": [{ "id": "F1", "name": "a.png", "size": 5, "url_private": "https://files.slack.com/a.png?t=xoxe-1" },
                  { "id": "F2", "mode": "hidden_by_limit" },
                  { "id": "F3", "is_external": true, "title": "Plan", "url_private": "https://docs.example/1" }] }),
    );
    assert!(said.is_pinned && said.title.is_none());
    let body = Value::Object(said.body);
    assert_eq!(
        body["content"],
        "hi\n_file is no longer at Slack_\n[Plan](https://docs.example/1)"
    );
    assert_eq!(body["edited_timestamp"], iso(1_500_000_060_000));
    assert_eq!(body["author"]["id"], "11");
    assert_eq!(
        body["reactions"][0],
        json!({ "emoji": { "id": null, "name": "\u{1f44d}\u{1f3fb}" }, "count": 3 })
    );
    assert_eq!(
        body["reactions"][1]["emoji"]["id"],
        json!(own_emoji("blob"))
    );
    assert_eq!(
        body["attachments"][0]["url"],
        "https://files.slack.com/a.png"
    );
}

#[test]
fn an_answer_that_was_also_sent_to_the_channel_stands_in_both() {
    let first = one(
        json!({ "user": "U1", "ts": "1500000000.0001", "thread_ts": "1500000000.0001", "reply_count": 1, "text": "q" }),
    );
    assert!(first.thread.is_none());
    assert_eq!(first.title.as_deref(), Some("q"));
    let value = json!({ "user": "U1", "ts": "1500000001.0001", "thread_ts": "1500000000.0001",
        "subtype": "thread_broadcast", "text": "a" });
    let (said, _) = read(&value, "C1", &names()).unwrap();
    let [channel, thread] = &said[..] else {
        panic!()
    };
    assert_eq!(
        (channel.thread.as_deref(), thread.thread.as_deref()),
        (None, Some("1500000000.0001"))
    );
    assert_eq!(
        channel.body["message_reference"]["message_id"],
        json!(first.number)
    );
    assert_eq!(
        (thread.body["type"].clone(), channel.body["type"].clone()),
        (json!(0), json!(19))
    );
    assert_ne!(channel.number, thread.number);
}

#[test]
fn an_app_speaks_under_the_name_it_took() {
    let said = one(
        json!({ "subtype": "bot_message", "bot_id": "B1", "username": "Build &amp; Test", "ts": "1500000000.0001",
        "text": "", "attachments": [
            { "title": "Failed", "title_link": "https://ci.example", "text": "*main*", "color": "danger", "ts": 1500000000,
              "fields": [{ "title": "Branch", "value": "main", "short": true }] },
            { "from_url": "https://news.example", "title": "News" }] }),
    );
    let body = Value::Object(said.body);
    assert_eq!(body["author"]["username"], "Build & Test");
    assert_eq!(body["author"]["id"], body["webhook_id"]);
    let cards = body["embeds"].as_array().unwrap();
    assert_eq!(cards.len(), 1);
    assert_eq!(
        (&cards[0]["description"], &cards[0]["color"]),
        (&json!("**main**"), &json!(0xa30200))
    );
}

#[test]
fn lines_nobody_said_are_told_apart() {
    let why = |value: Value| read(&value, "C1", &names()).unwrap_err();
    let ts = "1500000000.0001";
    assert_eq!(
        why(json!({ "subtype": "channel_join", "ts": ts })),
        LeftOut::System
    );
    assert_eq!(
        why(json!({ "subtype": "message_changed", "ts": ts })),
        LeftOut::Earlier
    );
    assert_eq!(why(json!({ "text": "x" })), LeftOut::Unreadable);
    assert_eq!(why(json!([1])), LeftOut::Unreadable);
    let new_kind =
        one(json!({ "subtype": "assistant_app_thread", "user": "U9", "ts": ts, "text": "" }));
    assert_eq!(new_kind.body["content"], "_a message without words_");
    assert_eq!(new_kind.body["author"]["global_name"], "Somebody at Slack");
}

#[test]
fn the_key_to_the_files_stands_in_no_message() {
    let whole = "https://files.slack.com/a.png?t=xoxe-1";
    let value = json!({ "user": "U1", "ts": "1500000000.0001",
        "text": format!("<{whole}> <{whole}|here> <https://a.example/?t=1>"),
        "files": [{ "id": "F1", "name": "a.png", "url_private": whole },
                  { "id": "F2", "is_external": true, "title": "Plan", "url_private": whole }],
        "attachments": [{ "title": "Shot", "title_link": whole, "image_url": whole }] });
    let (said, beside) = read(&value, "C1", &names()).unwrap();
    let text = Value::Object(said[0].body.clone()).to_string();
    assert!(!text.contains("xoxe"), "{text}");
    assert!(text.contains("https://a.example/?t=1"), "{text}");
    let address = "https://files.slack.com/a.png".to_owned();
    let whole = whole.to_owned();
    assert_eq!(beside.links, [Link { address, whole }]);
}

#[test]
fn whose_words_were_shared_is_a_mention() {
    let said = one(
        json!({ "user": "U1", "ts": "1500000000.0001", "text": "see",
        "attachments": [{ "is_share": true, "is_msg_unfurl": true, "from_url": "https://a.slack.com/x",
            "author_id": "U1", "author_name": "Ann", "text": "we sail at *six*" }] }),
    );
    let card = &said.body["embeds"][0];
    assert_eq!(card["description"], "<@11>\nwe sail at **six**");
    assert!(!card.to_string().contains("Ann"), "{card}");
}

#[test]
fn a_text_longer_than_any_at_slack_is_cut() {
    let said = one(json!({ "user": "U1", "ts": "1500000000.0001", "text": "a".repeat(50_000) }));
    assert_eq!(said.body["content"].as_str().map(str::len), Some(40_000));
}
