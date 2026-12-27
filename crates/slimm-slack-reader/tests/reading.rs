// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A whole export read back through the source a copy uses.

mod support;

use serde_json::{Value, json};
use slimm_discord::ids::Snowflake;
use slimm_discord_reader::{Cursor, Source};
use slimm_fake_slack::{Spec, small};
use support::Place;

fn number(value: &Value) -> u64 {
    slimm_discord::inbound::id(value).unwrap().0
}

fn named<'a>(channels: &'a [Value], name: &str) -> &'a Value {
    channels
        .iter()
        .find(|channel| channel["name"] == name)
        .unwrap()
}

#[tokio::test]
async fn a_small_workspace_comes_back_whole() {
    let place = Place::new();
    let zip = small::packed(&small::export("https://files.slack.com", true));
    let (summary, source) = place
        .open("Harbour Slack export Aug 14 2014 - Nov 14 2023.zip", &zip)
        .await;
    assert_eq!((summary.workspace.as_str(), summary.people), ("Harbour", 4));
    assert_eq!(
        (summary.channels, summary.archived, summary.private_channels),
        (3, 1, 1)
    );
    assert_eq!((summary.direct, summary.system, summary.earlier), (2, 1, 1));
    assert_eq!(
        (
            summary.messages,
            summary.threads,
            summary.files,
            summary.files_gone
        ),
        (13, 1, 2, 1)
    );
    assert_eq!(summary.oldest_ms, Some((small::BEGAN + 5) * 1000));
    assert_eq!(source.guild().await.unwrap()["name"], "Harbour");

    let channels = source.channels().await.unwrap();
    let general = named(&channels, "general");
    let page = source
        .page(number(&general["id"]), Cursor::Newest, 0)
        .await
        .unwrap();
    assert_eq!(page.len(), 9, "answers stand in their thread");
    let texts: Vec<_> = page
        .iter()
        .map(|m| m["content"].as_str().unwrap())
        .collect();
    assert_eq!(texts[0], "years later");
    assert_eq!(texts[7], "Which boat?");
    assert!(
        texts[8].starts_with("Hello **all**, see <#"),
        "{}",
        texts[8]
    );
    assert!(
        texts[2].contains("1. rope") && texts[2].contains("> ahoy"),
        "{}",
        texts[2]
    );

    let threads = source.active_threads().await.unwrap();
    let [thread] = &threads[..] else {
        panic!("{threads:?}")
    };
    assert_eq!(
        (thread["name"].as_str(), &thread["parent_id"]),
        (Some("Which boat?"), &general["id"])
    );
    assert_eq!(page[7]["thread"]["id"], thread["id"]);
    let answers = source
        .page(number(&thread["id"]), Cursor::After(0), 0)
        .await
        .unwrap();
    let answers: Vec<_> = answers
        .iter()
        .map(|m| m["content"].as_str().unwrap())
        .collect();
    assert_eq!(answers, ["Decided: blue", "The **blue** one"]);
    let all = source
        .count(number(&general["id"]), (None, None))
        .await
        .unwrap();
    assert_eq!(all, Some(11));

    let pins = source.pins(number(&general["id"]), None).await.unwrap();
    assert_eq!(pins["items"][0]["message"]["id"], page[5]["id"]);
    let captains = named(&channels, "captains");
    assert_eq!(
        captains["permission_overwrites"].as_array().unwrap().len(),
        2
    );
    let people = Value::from(source.members(0).await.unwrap()).to_string();
    assert!(people.contains("Ben Okoro") && !people.contains("harbour.example"));
}

#[tokio::test]
async fn the_same_file_gives_the_same_numbers_and_every_page_goes_on() {
    let spec = Spec {
        messages: 6000,
        channels: 3,
        days: 4,
        people: 20,
        since: 1_419_900_000,
        ..Spec::default()
    };
    let zip = spec.write(Vec::new()).unwrap();
    let mut seen = Vec::new();
    for _ in 0..2 {
        let place = Place::new();
        let (summary, source) = place.open("x.zip", &zip).await;
        assert_eq!(summary.messages, 6000);
        let mut all = Vec::new();
        let channels = source.channels().await.unwrap();
        for channel in channels
            .iter()
            .chain(&source.active_threads().await.unwrap())
        {
            let mut before = Cursor::Newest;
            loop {
                let page = source
                    .page(number(&channel["id"]), before, 0)
                    .await
                    .unwrap();
                let numbers: Vec<_> = page.iter().map(|m| Snowflake(number(&m["id"]))).collect();
                assert!(numbers.is_sorted_by(|a, b| a > b), "newest first");
                let Some(last) = numbers.last() else { break };
                before = Cursor::Before(last.0);
                all.extend(numbers);
            }
        }
        assert_eq!(all.len(), 6000);
        assert!(all.iter().min() < Some(&Snowflake(0)) && all.iter().max() > Some(&Snowflake(0)));
        seen.push(all);
    }
    assert_eq!(seen[0], seen[1]);
}

#[tokio::test]
async fn a_folder_around_everything_changes_nothing() {
    let mut files = small::export("", false);
    files
        .iter_mut()
        .for_each(|(name, _)| *name = format!("My export/{name}"));
    files.push(("__MACOSX/My export/users.json".to_owned(), Value::Null));
    let (summary, _) = Place::new().open("a.zip", &small::packed(&files)).await;
    assert_eq!((summary.messages, summary.workspace.as_str()), (12, ""));
}

/// Two workspaces of one organization can each have a channel of the same name.
#[tokio::test]
async fn what_was_said_in_a_private_channel_comes_out_in_no_other() {
    let day = |text: &str| json!([{ "user": "U1", "text": text, "ts": "1500000000.0001" }]);
    let files = [
        ("users.json", json!([{ "id": "U1", "name": "ann" }])),
        (
            "channels.json",
            json!([{ "id": "C1", "name": "crew" }, { "id": "G2", "name": "both" },
                   { "id": "D1", "name": "dm", "is_im": true },
                   { "id": "G3", "name": "mpdm-ann--ben-1", "is_mpim": true }]),
        ),
        (
            "groups.json",
            json!([{ "id": "G1", "name": "crew", "members": ["U1"] },
                   { "id": "G2", "name": "both", "members": ["U1"] }]),
        ),
        ("crew/2017-07-14.json", day("secret")),
        ("both/2017-07-14.json", day("secret")),
        ("dm/2017-07-14.json", day("direct")),
        ("mpdm-ann--ben-1/2017-07-14.json", day("direct")),
    ];
    let files = files.map(|(name, value)| (name.to_owned(), value));
    let place = Place::new();
    let (summary, source) = place.open("a.zip", &small::packed(&files)).await;
    assert_eq!(
        (summary.channels, summary.private_channels, summary.messages),
        (3, 2, 2)
    );
    for channel in source.channels().await.unwrap() {
        let is_private = !channel["permission_overwrites"]
            .as_array()
            .unwrap()
            .is_empty();
        let said = source.page(number(&channel["id"]), Cursor::Newest, 0).await;
        assert_eq!(!said.unwrap().is_empty(), is_private, "{channel}");
    }
}

/// Two channels that want the same number for one moment.
#[tokio::test]
async fn a_message_keeps_the_number_an_earlier_copy_gave_it() {
    let export = |channels: &[&str]| {
        let said = json!([
            { "type": "message", "user": "U1", "text": "head", "ts": "1700000001.000100", "thread_ts": "1700000001.000100", "reply_count": 1 },
            { "type": "message", "user": "U1", "text": "both", "ts": "1700000002.000100", "thread_ts": "1700000001.000100", "subtype": "thread_broadcast" },
        ]);
        let listed: Vec<_> = channels
            .iter()
            .map(|id| {
                json!({ "id": id, "name": id.to_lowercase(), "created": 1_600_000_000,
                              "pins": [{ "id": "1700000001.000100", "created": 1_700_000_009 }] })
            })
            .collect();
        let mut files = vec![
            (
                "users.json".to_owned(),
                json!([{ "id": "U1", "name": "ann" }]),
            ),
            ("channels.json".to_owned(), json!(listed)),
        ];
        for id in channels {
            files.push((
                format!("{}/2023-11-14.json", id.to_lowercase()),
                said.clone(),
            ));
        }
        small::packed(&files)
    };
    let (first, second) = ("C000010", "C000016");
    let mut place = Place::new();
    place.open("x.zip", &export(&[second])).await;
    let alone = place.numbers().await;
    assert_eq!(
        alone.len(),
        4,
        "a thread, its two messages, and one again in the channel"
    );
    place.1.clone_from(&alone);

    place.open("x.zip", &export(&[first, second])).await;
    let both = place.numbers().await;
    assert_eq!(both.len(), 8);
    assert!(alone.iter().all(|held| both.contains(held)), "{both:?}");
    assert_eq!(
        place.pins().await,
        2,
        "a pin follows a message that gave way"
    );

    place.1.clone_from(&both);
    place.open("x.zip", &export(&[first])).await;
    let left = place.numbers().await;
    assert_eq!(left.len(), 4);
    assert!(left.iter().all(|held| both.contains(held)), "{left:?}");
}
