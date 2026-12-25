// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Replays what whisper base wrote for spoken kicks and timeouts, as measured in
//! docs/research/voice-command-names-2026-12-21.md, and holds the numbers that note reports.

use serde_json::Value;

use super::{Act, Order};
use crate::call_audio::commands::names::{Person, match_people};
use crate::call_audio::commands::{Listening, Parsed, WakePhrase};
use crate::ids::UserId;

#[derive(serde::Deserialize)]
struct Fixture {
    phrase: String,
    names: Vec<String>,
    clips: Vec<Clip>,
}

#[derive(serde::Deserialize)]
struct Clip {
    voice: String,
    said: String,
    heard: Vec<String>,
    expect: Value,
    phrase: bool,
}

#[derive(Default, Debug)]
struct Tally {
    said: usize,
    parsed: usize,
    act_right: usize,
    length_right: usize,
    timeouts: usize,
    small_listed: usize,
    small_first: usize,
    all_listed: usize,
    all_first: usize,
    ordinary_with_phrase: usize,
    ordinary_offered: usize,
}

fn load() -> Fixture {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../docs/research/voice-command-names-2026-12-21-fixture.json"
    );
    serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap()
}

fn first_order(clip: &Clip, phrase: &WakePhrase) -> Option<Order> {
    let (session, who) = (uuid::Uuid::now_v7(), UserId::generate());
    let mut ears = Listening::default();
    clip.heard.iter().enumerate().find_map(|(n, line)| {
        let at = i64::try_from(n).unwrap() * 2_000;
        match ears.hear((session, who), at, line, phrase) {
            Parsed::Moderate(order) => Some(order),
            _ => None,
        }
    })
}

fn pool(names: &[String]) -> Vec<Person> {
    names
        .iter()
        .map(|name| Person {
            id: UserId::generate(),
            names: vec![name.clone(), name.to_lowercase().replace(' ', "")],
        })
        .collect()
}

/// The target and the five people after it in the pool, as a small call.
fn small_call(people: &[Person], target: usize) -> Vec<Person> {
    (0..6)
        .map(|k| people[(target + k) % people.len()].clone())
        .collect()
}

fn listed(heard: &str, call: &[Person], target: UserId) -> (bool, bool) {
    let found = match_people(heard, call).ids;
    (found.contains(&target), found.first() == Some(&target))
}

fn tally(fixture: &Fixture) -> Tally {
    let phrase = WakePhrase::parse(&fixture.phrase).unwrap();
    let people = pool(&fixture.names);
    let mut t = Tally::default();
    let mut by_name: std::collections::BTreeMap<String, usize> = Default::default();
    let mut voices: std::collections::BTreeMap<&str, (usize, usize, usize)> = Default::default();
    for clip in fixture.clips.iter().filter(|c| c.expect.is_object()) {
        t.said += 1;
        let seen = voices.entry(&clip.voice).or_default();
        seen.0 += 1;
        let Some(order) = first_order(clip, &phrase) else {
            continue;
        };
        seen.1 += 1;
        t.parsed += 1;
        let want_timeout = clip.expect["act"] == "time_out";
        let seconds = clip.expect["seconds"].as_u64();
        match order.act {
            Act::Eject if !want_timeout => t.act_right += 1,
            Act::TimeOut { seconds: got } if want_timeout => {
                t.act_right += 1;
                t.timeouts += 1;
                t.length_right += usize::from(Some(u64::from(got)) == seconds);
            }
            _ => {}
        }
        let name = clip.expect["name"].as_str().unwrap();
        let target = fixture.names.iter().position(|n| n == name).unwrap();
        let (in_small, first_small) =
            listed(&order.name, &small_call(&people, target), people[target].id);
        let (in_all, first_all) = listed(&order.name, &people, people[target].id);
        seen.2 += usize::from(in_small);
        *by_name.entry(name.to_owned()).or_default() += usize::from(in_small);
        t.small_listed += usize::from(in_small);
        t.small_first += usize::from(first_small);
        t.all_listed += usize::from(in_all);
        t.all_first += usize::from(first_all);
    }
    for clip in fixture
        .clips
        .iter()
        .filter(|c| c.phrase && !c.expect.is_object())
    {
        t.ordinary_with_phrase += 1;
        t.ordinary_offered += usize::from(first_order(clip, &phrase).is_some());
    }
    eprintln!("per name (listed of 4 voices): {by_name:?}");
    eprintln!("per voice (said, parsed, listed in a small call): {voices:?}");
    t
}

#[test]
fn no_line_without_the_phrase_is_ever_an_order() {
    let fixture = load();
    let phrase = WakePhrase::parse(&fixture.phrase).unwrap();
    for clip in fixture.clips.iter().filter(|c| !c.phrase) {
        assert!(
            first_order(clip, &phrase).is_none(),
            "{:?} heard as {:?}",
            clip.said,
            clip.heard
        );
    }
}

#[test]
fn the_measured_whisper_text_gives_the_numbers_the_research_note_reports() {
    let fixture = load();
    let t = tally(&fixture);
    eprintln!("{t:#?}");
    assert_eq!(t.said, MEASURED.said);
    assert_eq!(t.timeouts, MEASURED.timeouts);
    assert_eq!(t.ordinary_with_phrase, MEASURED.ordinary_with_phrase);
    assert_eq!(t.ordinary_offered, MEASURED.ordinary_offered);
    assert!(t.parsed >= MEASURED.parsed, "{t:?}");
    assert!(t.act_right >= MEASURED.act_right, "{t:?}");
    assert!(t.length_right >= MEASURED.length_right, "{t:?}");
    assert!(t.small_listed >= MEASURED.small_listed, "{t:?}");
    assert!(t.small_first >= MEASURED.small_first, "{t:?}");
    assert!(t.all_listed >= MEASURED.all_listed, "{t:?}");
    assert!(t.all_first >= MEASURED.all_first, "{t:?}");
}

/// What the 2026-12-21 run measured: 4 voices, 44 lines each that name someone, and 16 ordinary lines that begin with the phrase.
/// Counted with the parser of 2026-12-24, which also takes the phrase as one word and names by sound.
const MEASURED: Tally = Tally {
    said: 176,
    parsed: 149,
    act_right: 149,
    length_right: 90,
    timeouts: 93,
    small_listed: 89,
    small_first: 89,
    all_listed: 89,
    all_first: 89,
    ordinary_with_phrase: 16,
    ordinary_offered: 0,
};
