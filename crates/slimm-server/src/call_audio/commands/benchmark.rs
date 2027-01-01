// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Scores what an engine wrote for the listener benchmark's spoken commands with the real parser.
//! Opt in with `LISTENER_BENCH_MANIFEST` and `LISTENER_BENCH_RESULTS` (files, comma separated);
//! docs/research/listener-benchmark-2026-12-24.md says how.

use std::collections::{BTreeMap, HashMap};

use super::moderation::{Act, Order};
use super::names::{Person, match_people};
use super::{Listening, Parsed, WakePhrase};
use crate::arrange::Arrange as _;
use crate::ids::UserId;

#[derive(serde::Deserialize)]
struct Clip {
    file: String,
    condition: String,
    expect: Option<String>,
    name: Option<String>,
}

#[derive(serde::Deserialize)]
struct Heard {
    file: String,
    text: String,
    start_ms: i64,
}

fn acted_on(lines: &[Heard], phrase: &WakePhrase) -> (&'static str, Option<Order>) {
    let key = (uuid::Uuid::now_v7(), UserId::generate());
    let mut ears = Listening::default();
    lines
        .iter()
        .find_map(
            |line| match ears.hear(key, line.start_ms, &line.text, phrase) {
                Parsed::None | Parsed::Wake => None,
                Parsed::Mark => Some(("mark", None)),
                Parsed::Note(_) => Some(("note", None)),
                Parsed::Stream(_) => Some(("stream", None)),
                Parsed::Moderate(order) => {
                    let act = match order.act {
                        Act::Eject => "kick",
                        Act::TimeOut { .. } => "timeout",
                    };
                    Some((act, Some(order)))
                }
            },
        )
        .unwrap_or(("none", None))
}

fn read(path: &str) -> String {
    std::fs::read_to_string(path).unwrap_or_else(|e| panic!("{path}: {e}"))
}

fn score(clips: &[Clip], results: &str) {
    let phrase = WakePhrase::parse(super::DEFAULT_PHRASE).unwrap();
    let mut heard: HashMap<String, Vec<Heard>> = HashMap::new();
    for line in read(results).lines() {
        let row: Heard = serde_json::from_str(line).unwrap();
        heard.entry(row.file.clone()).or_default().push(row);
    }
    let mut names: Vec<&String> = clips.iter().filter_map(|c| c.name.as_ref()).collect();
    names.arrange();
    names.dedup();
    let people: Vec<Person> = names
        .iter()
        .map(|name| Person {
            id: UserId::generate(),
            names: vec![(*name).clone(), name.to_lowercase().replace(' ', "")],
        })
        .collect();
    let mut tally: BTreeMap<String, (usize, usize)> = BTreeMap::new();
    let mut missed = Vec::new();
    for clip in clips {
        let (lines, Some(expect)) = (heard.get(&clip.file), &clip.expect) else {
            // Meetings and read speech hold no command, so anything acted on there is a false one.
            let wrong = heard
                .get(&clip.file)
                .is_some_and(|l| acted_on(l, &phrase).0 != "none");
            let row = tally
                .entry("false command in real speech".into())
                .or_default();
            *row = (row.0 + usize::from(wrong), row.1 + 1);
            continue;
        };
        let (act, order) = lines.map_or(("none", None), |l| acted_on(l, &phrase));
        let right = act == expect;
        let key = match (&clip.name, expect.as_str()) {
            (Some(_), _) => "kick or timeout understood".to_owned(),
            (None, "none") => "ordinary line left alone".to_owned(),
            _ => format!("command heard, {}", clip.condition),
        };
        let row = tally.entry(key).or_default();
        *row = (row.0 + usize::from(right), row.1 + 1);
        if let Some(name) = &clip.name {
            let target = people[names.iter().position(|n| *n == name).unwrap()].id;
            let listed = order.map_or_else(Vec::new, |o| match_people(&o.name, &people).ids);
            let row = tally.entry("right person listed".into()).or_default();
            *row = (row.0 + usize::from(listed.contains(&target)), row.1 + 1);
            let row = tally.entry("only others listed".into()).or_default();
            let wrong = !listed.is_empty() && !listed.contains(&target);
            *row = (row.0 + usize::from(wrong), row.1 + 1);
        } else if !right {
            let wrote: Vec<&str> = lines
                .into_iter()
                .flatten()
                .map(|l| l.text.as_str())
                .collect();
            missed.push(format!("{} -> {act}: {wrote:?}", clip.file));
        }
    }
    println!("== {results}");
    for (key, (right, of)) in tally {
        println!("{key}: {right} of {of}");
    }
    if std::env::var_os("LISTENER_BENCH_MISSES").is_some() {
        println!("{}", missed.join("\n"));
    }
}

#[test]
fn score_the_listener_benchmark() {
    let (Ok(manifest), Ok(results)) = (
        std::env::var("LISTENER_BENCH_MANIFEST"),
        std::env::var("LISTENER_BENCH_RESULTS"),
    ) else {
        eprintln!("skipped: LISTENER_BENCH_MANIFEST and LISTENER_BENCH_RESULTS are not both set");
        return;
    };
    let clips: Vec<Clip> = serde_json::from_str(&read(&manifest)).unwrap();
    for path in results.split(',') {
        score(&clips, path);
    }
}
