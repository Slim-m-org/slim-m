// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A whole export read back through the source a copy uses.

mod support;

use serde_json::Value;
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
