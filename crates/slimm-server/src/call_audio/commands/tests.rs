// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use super::*;
use crate::ids::UserId;

fn phrase() -> WakePhrase {
    WakePhrase::parse(DEFAULT_PHRASE).unwrap()
}

#[test]
fn the_phrase_then_a_verb_is_a_command() {
    let p = phrase();
    assert_eq!(parse("Hey Space, mark that.", &p), Parsed::Mark);
    assert_eq!(parse("hey space bookmark this", &p), Parsed::Mark);
    assert_eq!(parse("Hey space, clip that!", &p), Parsed::Mark);
    assert_eq!(
        parse("Okay so hey space, please mark that.", &p),
        Parsed::Mark
    );
    assert_eq!(
        parse("The build looks wrong, hey space, mark that.", &p),
        Parsed::Mark
    );
    assert_eq!(
        parse("Hey space, note call the plumber tomorrow.", &p),
        Parsed::Note("call the plumber tomorrow".into())
    );
    assert_eq!(parse("Hey spaced, mark that", &p), Parsed::Mark);
}

#[test]
fn a_hey_heard_as_hi_k_or_case_wakes_only_at_the_start_of_a_line() {
    let p = phrase();
    for line in [
        "case pace, mark this.",
        "K space, mark this.",
        "Hi space, mark that",
        "Hi space, note buy milk",
        "k space, pause stream",
        "Okay so k space, mark that",
    ] {
        assert_ne!(parse(line, &p), Parsed::None, "{line}");
    }
    assert_eq!(parse("Hi space.", &p), Parsed::Wake);
    for line in [
        "in case space is tight, mark that down",
        "hi spencer, mark that",
        "k, space it out, mark that",
        "just in case, mark that",
        "in case of space issues, pause the stream",
        "In k-space, note that the centre holds the contrast.",
        "Press K, space, play.",
        "Then hit K, space, pause.",
        "Use lower case, space, mark the end with a dot",
        "In this case, spaces mark the end of a word",
        "We put it in the case. Space.",
        "Special K, space.",
        "Say hi, space.",
        "Say hi, space, mark that",
    ] {
        assert_eq!(parse(line, &p), Parsed::None, "{line}");
    }
}

#[test]
fn nothing_else_is_acted_on() {
    let p = phrase();
    for line in [
        "hey, space it out a bit more",
        "that clip was really funny",
        "mark my words, it will rain",
        "we should mark that down as done",
        "hey Mark, did you see that",
        "hey Spencer, mark that",
        "hey Stacey, mark that one for me",
        "hey place, mark that",
        "hey space, note",
        "hey space, you can mark that later",
    ] {
        assert_eq!(parse(line, &p), Parsed::None, "{line}");
    }
    assert_eq!(parse("Hey space.", &p), Parsed::Wake);
    assert_eq!(parse("hey space, um", &p), Parsed::Wake);
}

#[test]
fn a_dropped_hey_counts_with_a_command_right_after_or_alone() {
    let p = phrase();
    for line in [
        "A Space Clip That.",
        "A space. Clip that.",
        "a space, mark that",
        "Ay space, bookmark this",
        "eh space mark that",
        "8 space, clip that",
        "Okay so a space, please mark that",
    ] {
        assert_eq!(parse(line, &p), Parsed::Mark, "{line}");
    }
    assert_eq!(
        parse("A space, note call the plumber", &p),
        Parsed::Note("call the plumber".into())
    );
    for line in ["A space.", "ay space", "8 spaces,", "Okay, a space"] {
        assert_eq!(parse(line, &p), Parsed::Wake, "{line}");
    }
}

#[test]
fn a_dropped_hey_is_ignored_inside_a_sentence() {
    let p = phrase();
    for line in [
        "a space to mark things",
        "we found a space to park",
        "I need a space, mark my words",
        "is there a space? mark that",
        "that was a space clip that fell off",
        "a space, you can mark that later",
        "a space, note",
        "a spaceship, mark that",
        "a place, mark that",
        "8 days to space, mark that",
        "a mark that",
        "the a space",
    ] {
        assert_eq!(parse(line, &p), Parsed::None, "{line}");
    }
}

#[test]
fn a_dropped_hey_is_only_for_a_phrase_that_starts_with_hey() {
    let orbit = WakePhrase::parse("computer space").unwrap();
    assert_eq!(parse("a space, mark that", &orbit), Parsed::None);
    assert_eq!(parse("a space", &orbit), Parsed::None);
}

#[test]
fn a_note_is_cut_to_500_characters() {
    let long = format!("hey space note {}", "word ".repeat(200));
    let Parsed::Note(text) = parse(&long, &phrase()) else {
        panic!("a note");
    };
    assert_eq!(text.chars().count(), 500);
}

#[test]
fn a_phrase_must_be_two_to_four_words_without_command_words() {
    assert!(WakePhrase::parse("hey").is_err());
    assert!(WakePhrase::parse("hey there you lovely space").is_err());
    assert!(WakePhrase::parse("hey mark").is_err());
    assert!(WakePhrase::parse("hey sp4ce").is_err());
    assert!(WakePhrase::parse(&"a ".repeat(30)).is_err());
    assert_eq!(
        WakePhrase::parse("  Hey   Orbit ").unwrap().text(),
        "hey orbit"
    );
}

#[test]
fn a_wake_arms_the_speaker_for_ten_seconds_and_a_command_cools_down() {
    let p = phrase();
    let (session, alex, sam) = (uuid::Uuid::now_v7(), UserId::generate(), UserId::generate());
    let mut ears = Listening::default();
    assert_eq!(
        ears.hear((session, alex), 0, "Hey space.", &p),
        Parsed::Wake
    );
    assert_eq!(
        ears.hear((session, sam), 1_000, "Mark that.", &p),
        Parsed::None,
        "only the speaker who woke it"
    );
    assert_eq!(
        ears.hear((session, alex), 2_000, "Mark that.", &p),
        Parsed::Mark
    );
    assert_eq!(
        ears.hear((session, alex), 3_000, "hey space mark that", &p),
        Parsed::None,
        "a second command inside 5 s is ignored"
    );
    assert_eq!(
        ears.hear((session, alex), 8_000, "hey space mark that", &p),
        Parsed::Mark
    );
    assert_eq!(
        ears.hear((session, alex), 20_000, "Hey space.", &p),
        Parsed::Wake
    );
    assert_eq!(
        ears.hear((session, alex), 31_000, "mark that", &p),
        Parsed::None,
        "the wake lapses after 10 s"
    );
}

#[test]
fn pause_and_play_name_the_stream_or_nothing() {
    let p = phrase();
    for line in [
        "Hey space, pause stream.",
        "Hey space, pause the stream",
        "Hey Space, pause the movie.",
        "hey space pause",
        "Hey space, please pause it",
        "hey space, pause this video please",
        "Hey space, pause the watch party",
        "A space, pause stream.",
        "Hey, Pace, pause stream.",
        "Hey Space, post-stream.",
        "Hey Space, post the movie",
        "hey space, pausestream",
    ] {
        assert_eq!(
            parse(line, &p),
            Parsed::Stream(StreamAction::Pause),
            "{line}"
        );
    }
    for line in [
        "Hey Space, play stream.",
        "Hey space, play.",
        "hey space, resume",
        "Hey Space, resume!",
        "hey space, unpause the film",
        "Okay so hey space, play the movie",
        "hey space player",
        "Hey space, player.",
        "Hey space, playstream.",
    ] {
        assert_eq!(
            parse(line, &p),
            Parsed::Stream(StreamAction::Play),
            "{line}"
        );
    }
}

#[test]
fn pause_and_play_in_ordinary_talk_do_nothing() {
    let p = phrase();
    for line in [
        "I will pause for a second and then carry on.",
        "Can you play that song again later?",
        "Play the movie when everyone is here.",
        "The stream keeps pausing for me.",
        "Hey Spencer, resume the meeting notes please.",
        "There is not much space on this drive, pause the download.",
        "hey space, play despacito",
        "hey space, pause for a moment",
        "hey space, pause the stream and mark that",
        "hey space, play the movie tomorrow",
        "hey space, players are ready",
        "hey space, player two joined",
        "hey space, resume the meeting notes",
        "hey space, pause the",
        "player",
        "hey Mark, pause the stream",
        "hey space, post it",
        "hey space, post a message",
        "hey space, post",
    ] {
        assert_eq!(parse(line, &p), Parsed::None, "{line}");
    }
}

#[test]
fn a_stream_command_after_a_wake_is_taken_from_the_next_line() {
    let p = phrase();
    let (session, who) = (uuid::Uuid::now_v7(), UserId::generate());
    let mut ears = Listening::default();
    assert_eq!(ears.hear((session, who), 0, "Hey space.", &p), Parsed::Wake);
    assert_eq!(
        ears.hear((session, who), 2_000, "Pause.", &p),
        Parsed::Stream(StreamAction::Pause)
    );
    assert_eq!(
        ears.hear((session, who), 9_000, "pause", &p),
        Parsed::None,
        "without a wake, a bare verb is only talk"
    );
}

#[test]
fn a_name_for_mark_this_counts_only_alone() {
    let p = phrase();
    let (session, who) = (uuid::Uuid::now_v7(), UserId::generate());
    let mut ears = Listening::default();
    assert_eq!(ears.hear((session, who), 0, "Hey Space.", &p), Parsed::Wake);
    assert_eq!(ears.hear((session, who), 2_000, "Marcus", &p), Parsed::Mark);
    assert_eq!(parse("Hey space, Marcus", &p), Parsed::Mark);
    assert_eq!(
        parse("Hey space, Marcus can you look at this", &p),
        Parsed::None
    );
    assert_eq!(parse("Marcus", &p), Parsed::None);
}

#[test]
fn a_note_drops_a_this_or_that_only_when_punctuation_follows_it() {
    let p = phrase();
    for (line, want) in [
        ("Hey space, note this, buy milk.", "buy milk"),
        (
            "Hey Space, note that: we ship on Friday",
            "we ship on friday",
        ),
        ("hey space, note this. call Ada", "call ada"),
        ("hey space note buy milk", "buy milk"),
        (
            "hey space note down payment due Friday",
            "down payment due friday",
        ),
        (
            "hey space, note that guy owes me ten",
            "that guy owes me ten",
        ),
        ("hey space, note this is important", "this is important"),
        ("hey space, note that's Bob's number", "that s bob s number"),
        ("hey space, note that\u{2019}s fine", "that s fine"),
    ] {
        assert_eq!(parse(line, &p), Parsed::Note(want.into()), "{line}");
    }
    assert_eq!(parse("Hey space, note this", &p), Parsed::None);
    assert_eq!(parse("Hey space, note that.", &p), Parsed::None);
    assert_eq!(parse("Hey space, note this, ", &p), Parsed::None);
}

#[test]
fn a_wake_and_a_cooldown_survive_the_lag_between_speech_and_the_line() {
    let p = phrase();
    let (session, who) = (uuid::Uuid::now_v7(), UserId::generate());
    let mut ears = Listening::default();
    assert_eq!(ears.hear((session, who), 0, "Hey space.", &p), Parsed::Wake);
    ears.prune(12_000);
    assert_eq!(
        ears.hear((session, who), 8_000, "Mark that.", &p),
        Parsed::Mark,
        "pruned past the wake's end, before a line said within it arrived"
    );
    ears.prune(14_000);
    assert_eq!(
        ears.hear((session, who), 9_000, "hey space mark that", &p),
        Parsed::None,
        "the cooldown outlives a prune on lagging wall time"
    );
    ears.prune(200_000);
    assert_eq!(
        ears.hear((session, who), 10_000, "hey space mark that", &p),
        Parsed::Mark,
        "and goes once it is long past"
    );
}

#[derive(serde::Deserialize)]
struct Fixture {
    phrase: String,
    clips: Vec<Clip>,
}

#[derive(serde::Deserialize)]
struct Clip {
    said: String,
    heard: Vec<String>,
    expect: String,
    /// Whisper's text no longer holds the phrase, so no parser could act on it.
    #[serde(default)]
    lost: bool,
}

fn first_command(clip: &Clip, phrase: &WakePhrase) -> &'static str {
    let (session, who) = (uuid::Uuid::now_v7(), UserId::generate());
    let mut ears = Listening::default();
    for (n, line) in clip.heard.iter().enumerate() {
        let at = i64::try_from(n).unwrap() * 2_000;
        match ears.hear((session, who), at, line, phrase) {
            Parsed::Mark => return "mark",
            Parsed::Note(_) => return "note",
            Parsed::Stream(StreamAction::Pause) => return "pause",
            Parsed::Stream(StreamAction::Play) => return "play",
            Parsed::Moderate(_) => return "moderate",
            Parsed::None | Parsed::Wake => {}
        }
    }
    "none"
}

/// Every line whisper heard in the measurement: no false command, and every command it heard whole.
#[test]
fn the_measured_whisper_text_parses_as_the_research_note_says() {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../docs/research/voice-command-phrase-2026-11-22-fixture.json"
    );
    let fixture: Fixture = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    let phrase = WakePhrase::parse(&fixture.phrase).unwrap();
    for clip in &fixture.clips {
        let got = first_command(clip, &phrase);
        if clip.expect == "none" {
            assert_eq!(got, "none", "{:?} heard as {:?}", clip.said, clip.heard);
        } else if !clip.lost {
            assert_eq!(
                got, clip.expect,
                "{:?} heard as {:?}",
                clip.said, clip.heard
            );
        }
    }
}

/// Every line the base model wrote when the 2026-12-21 run played synthetic speech through a real server, listener and LiveKit.
#[test]
fn the_text_of_the_end_to_end_run_parses_as_the_research_note_says() {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../docs/research/voice-command-phrase-2026-12-21-fixture.json"
    );
    let fixture: Fixture = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    let phrase = WakePhrase::parse(&fixture.phrase).unwrap();
    let mut failures = Vec::new();
    for clip in fixture.clips.iter().filter(|c| !c.lost) {
        let got = first_command(clip, &phrase);
        if got != clip.expect {
            failures.push(format!(
                "{:?} heard as {:?}: {got}, wanted {}",
                clip.said, clip.heard, clip.expect
            ));
        }
    }
    assert!(failures.is_empty(), "{}", failures.join("\n"));
}

#[test]
fn the_phrase_written_as_one_word_still_wakes() {
    let phrase = WakePhrase::parse(DEFAULT_PHRASE).unwrap();
    for text in [
        "Heyspace, mark that",
        "Hayspace mark this.",
        "Payspace, mark",
    ] {
        assert_eq!(parse(text, &phrase), Parsed::Mark, "{text}");
    }
    assert_eq!(parse("Heyspace.", &phrase), Parsed::Wake);
    for text in ["Myspace, mark that", "The workspace mark", "Aerospace note"] {
        assert_eq!(parse(text, &phrase), Parsed::None, "{text}");
    }
}
