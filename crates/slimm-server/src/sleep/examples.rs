// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The messages as other programs read and write them. `examples.jsonl` is copied from one of
//! those, so a change of a line there breaks somebody who is not in this repository.

use serde_json::{Value, json};

use super::control::{Question, Status, Verdict};
use super::note::Note;
use crate::http::ws::parked::DoorFrame;

/// The examples that hold all of `fields`.
fn with(fields: &[&str]) -> Vec<Value> {
    let lines = include_str!("examples.jsonl").lines();
    let all = lines.map(|line| serde_json::from_str::<Value>(line).unwrap());
    let found: Vec<_> = all
        .filter(|line| fields.iter().all(|field| line.get(field).is_some()))
        .collect();
    assert!(!found.is_empty(), "{fields:?}");
    found
}

/// Every field of `example` is in `ours` with the same value; ours may say more.
fn says(ours: &impl serde::Serialize, example: &Value) {
    let ours = serde_json::to_value(ours).unwrap();
    for (field, value) in example.as_object().unwrap() {
        assert_eq!(ours.get(field), Some(value), "{field} of {ours}");
    }
}

#[test]
fn every_question_is_understood_also_with_a_field_nobody_knows_yet() {
    for mut question in with(&["ask"]) {
        question["new"] = json!(1);
        let read: Question = serde_json::from_value(question.clone()).unwrap();
        let is_same = match read {
            Question::Status => question["ask"] == "status",
            Question::Attached => question["ask"] == "attached",
            Question::Sleep { park, quiet_ms } => park && quiet_ms == Some(3000),
        };
        assert!(is_same, "{question}");
    }
}

#[test]
fn the_answers_have_the_fields_others_read() {
    let because = || vec!["connections"];
    for example in with(&["sleep"]) {
        let is_no = example["sleep"] == false;
        let verdict = Verdict {
            sleep: !is_no,
            because: if is_no { because() } else { Vec::new() },
            next_due_at: example["next_due_at"].as_i64(),
            ask_again_at: example["ask_again_at"].as_i64(),
        };
        says(&verdict, &example);
    }
    for example in with(&["awake_because"]) {
        let status = Status {
            version: "0.123.1",
            connections: 3,
            parkable: 0,
            quiet_since: None,
            awake_because: vec!["connections", "pushes"],
            next_due_at: example["next_due_at"].as_i64(),
        };
        says(&status, &example);
    }
}

/// Left out, `next_due_at` would mean "unknown" to a reader and not "never".
#[test]
fn the_note_says_when_the_next_thing_is_due_or_that_nothing_is() {
    let notes = with(&["next_due_at"]).into_iter();
    for example in
        notes.filter(|line| line.get("sleep").is_none() && line.get("awake_because").is_none())
    {
        let note: Note = serde_json::from_value(example.clone()).unwrap();
        says(&note, &example);
    }
}

#[test]
fn the_frames_between_door_and_server_are_the_agreed_ones() {
    for example in with(&["type"]) {
        let frame: DoorFrame = serde_json::from_value(example.clone()).unwrap();
        says(&frame, &example);
    }
}
