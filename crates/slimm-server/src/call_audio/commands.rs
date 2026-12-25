// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Spoken marks (decision 0113, amended 2026-11-22): "hey space, mark that" and
//! "hey space, note ..." read from a transcript line the server already kept.
//! Nothing here hears audio; it reads text, and only for a Space that turned
//! voice commands on. The rules and the measurement behind them are in
//! docs/research/voice-command-phrase-2026-11-22.md.

use std::collections::HashMap;

pub use moderation::{Act, Order};

pub mod moderation;
pub mod names;

/// The phrase a Space starts with.
pub const DEFAULT_PHRASE: &str = "hey space";
/// The longest note a command keeps, as for a typed note.
const MAX_NOTE_CHARS: usize = 500;
/// How long a line that is only the phrase waits for its command.
pub const ARM_MS: i64 = 10_000;
/// The least time between two commands from one speaker.
pub const COOLDOWN_MS: i64 = 5_000;

const FILLERS: [&str; 5] = ["please", "um", "uh", "okay", "ok"];
/// What can come before the phrase at the start of a line without it being part of a sentence.
const LEAD_INS: [&str; 6] = ["please", "um", "uh", "okay", "ok", "so"];
/// How a soft "hey" is written when it is dropped; taken only where a command follows or the line is the phrase.
const SOFT_HEY: [&str; 7] = ["a", "ay", "eh", "8", "hi", "k", "case"];
/// "clip" counts as a mark: it is what people say, and a mark is all this records.
const MARK_VERBS: [&str; 3] = ["mark", "bookmark", "clip"];
const RESERVED: [&str; 3] = ["mark", "note", "bookmark"];
/// "mark this" written as a name; it counts only when it is the whole command.
const MARK_ALONE_WORD: &str = "marcus";
const PAUSE_VERBS: [&str; 1] = ["pause"];
/// What the base model was heard to write for "play" alone, "pause stream" and "play stream"; see `stream`.
const PLAY_VERBS: [&str; 3] = ["play", "resume", "unpause"];
const PLAY_ONLY_WORD: &str = "player";
/// What a stream command may name after its verb; anything else is ordinary talk ("play despacito").
const STREAM_NOUNS: [&str; 8] = [
    "stream", "movie", "film", "video", "show", "playback", "it", "party",
];
const STREAM_DETERMINERS: [&str; 5] = ["the", "this", "that", "my", "our"];
/// What a note may start with that is not part of the note, when punctuation follows it.
const NOTE_LEAD: [&str; 2] = ["this", "that"];
/// How long a wake or cooldown outlives its speech time: lines reach the server 4 to 8 s after it.
const LINE_LAG_MS: i64 = 30_000;

/// What a spoken command asks of the stream playing in the speaker's call.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StreamAction {
    Pause,
    Play,
}

/// What one line asks for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Parsed {
    None,
    /// Only the phrase: the speaker's next line may carry the command.
    Wake,
    Mark,
    Note(String),
    Stream(StreamAction),
    /// "kick NAME" or "timeout NAME": only offered to the speaker, never acted on.
    Moderate(Order),
}

/// A Space's wake phrase, normalised into words.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WakePhrase(Vec<String>);

impl WakePhrase {
    /// The phrase, or why it cannot be one: 2 to 4 words of letters, 3 to 40
    /// characters, and none of the command words.
    pub fn parse(raw: &str) -> Result<Self, &'static str> {
        let trimmed = raw.trim();
        let chars = trimmed.chars().count();
        if !(3..=40).contains(&chars) {
            return Err("the wake phrase must be 3 to 40 characters");
        }
        if !trimmed
            .chars()
            .all(|c| c.is_alphabetic() || c == ' ' || c == '\'')
        {
            return Err("the wake phrase must be letters and spaces only");
        }
        let words = words(trimmed);
        if !(2..=4).contains(&words.len()) {
            return Err("the wake phrase must be 2 to 4 words");
        }
        if words.iter().any(|w| RESERVED.contains(&w.as_str())) {
            return Err("the wake phrase must not contain mark, note or bookmark");
        }
        Ok(Self(words))
    }

    /// The phrase as it is stored and shown.
    pub fn text(&self) -> String {
        self.0.join(" ")
    }
}

/// Lowercase words with punctuation dropped, so "Hey, Space!" reads as two words.
fn words(text: &str) -> Vec<String> {
    text.to_lowercase()
        .chars()
        .map(|c| if c.is_alphanumeric() { c } else { ' ' })
        .collect::<String>()
        .split_whitespace()
        .map(str::to_owned)
        .collect()
}

/// What whisper was measured to write for a short phrase word it misheard.
fn aliases(want: &str) -> &'static [&'static str] {
    match want {
        "hey" => &["pay", "hay"],
        _ => &[],
    }
}

/// One edit for a word of 4 or more letters, so "space" survives "spaced" but not "place".
fn close_enough(heard: &str, want: &str) -> bool {
    if heard == want || aliases(want).contains(&heard) {
        return true;
    }
    if want.chars().count() < 4 {
        return false;
    }
    edits(heard, want) <= 1
}

fn edits(a: &str, b: &str) -> usize {
    let b: Vec<char> = b.chars().collect();
    let mut prev: Vec<usize> = (0..=b.len()).collect();
    for (i, ca) in a.chars().enumerate() {
        let mut cur = vec![i + 1];
        for (j, cb) in b.iter().enumerate() {
            cur.push(
                (prev[j + 1] + 1)
                    .min(cur[j] + 1)
                    .min(prev[j] + usize::from(ca != *cb)),
            );
        }
        prev = cur;
    }
    prev[b.len()]
}

/// `heard` with a phrase written as one word ("heyspace", "payspace") taken apart again.
fn unglue(heard: Vec<String>, phrase: &WakePhrase) -> Vec<String> {
    let Some((first, rest)) = phrase.0.split_first() else {
        return heard;
    };
    let rest_joined = rest.concat();
    let glued = |word: &String| {
        std::iter::once(first.as_str())
            .chain(aliases(first).iter().copied())
            .any(|start| word.strip_prefix(start) == Some(rest_joined.as_str()))
    };
    heard
        .into_iter()
        .flat_map(|word| {
            if glued(&word) {
                phrase.0.clone()
            } else {
                vec![word]
            }
        })
        .collect()
}

/// The command in `rest`, the words after the phrase: one optional filler, then a verb.
fn command(rest: &[String], raw: &str) -> Parsed {
    let rest = match rest.first() {
        Some(first) if FILLERS.contains(&first.as_str()) => &rest[1..],
        _ => rest,
    };
    let Some(verb) = rest.first() else {
        return Parsed::None;
    };
    if MARK_VERBS.contains(&verb.as_str()) || (verb == MARK_ALONE_WORD && rest.len() == 1) {
        return Parsed::Mark;
    }
    if verb == "note" {
        return note(&rest[1..], raw);
    }
    if let Some(order) = moderation::order(rest) {
        return Parsed::Moderate(order);
    }
    stream(rest).map_or(Parsed::None, Parsed::Stream)
}

/// A note's text, without a leading "this" or "that" that ends its clause in `raw`; nothing left is no note.
fn note(text: &[String], raw: &str) -> Parsed {
    let text = match text.first() {
        Some(first)
            if NOTE_LEAD.contains(&first.as_str())
                && (text.len() == 1 || lead_ends_a_clause(raw, first)) =>
        {
            &text[1..]
        }
        _ => text,
    };
    if text.is_empty() {
        return Parsed::None;
    }
    Parsed::Note(text.join(" ").chars().take(MAX_NOTE_CHARS).collect())
}

/// Whether the word "note" in `raw` is followed by `lead` and then punctuation, as in "note this, buy milk".
fn lead_ends_a_clause(raw: &str, lead: &str) -> bool {
    let lower = raw.to_lowercase();
    lower.match_indices("note").any(|(at, _)| {
        let after = &lower[at + 4..];
        let boundary = |c: Option<char>| c.is_none_or(|c| !c.is_alphanumeric());
        boundary(lower[..at].chars().next_back())
            && after
                .trim_start()
                .strip_prefix(lead)
                .and_then(|rest| rest.chars().next())
                .is_some_and(|c| {
                    !c.is_alphanumeric() && !c.is_whitespace() && !matches!(c, '\'' | '\u{2019}')
                })
    })
}

/// A pause or play verb alone, or with one stream noun after it ("pause the movie", "play stream").
fn stream(rest: &[String]) -> Option<StreamAction> {
    let (verb, object) = rest.split_first()?;
    let action = match verb.as_str() {
        v if PAUSE_VERBS.contains(&v) => StreamAction::Pause,
        v if PLAY_VERBS.contains(&v) => StreamAction::Play,
        PLAY_ONLY_WORD if object.is_empty() => return Some(StreamAction::Play),
        "playstream" if object.is_empty() => return Some(StreamAction::Play),
        "pausestream" if object.is_empty() => return Some(StreamAction::Pause),
        "post" if object.first().is_some_and(|w| w != "it") => StreamAction::Pause,
        _ => return None,
    };
    let object = match object.split_last() {
        Some((last, head)) if last == "please" => head,
        _ => object,
    };
    let noun = match object.split_first() {
        Some((first, tail)) if STREAM_DETERMINERS.contains(&first.as_str()) => tail,
        _ => object,
    };
    let named = match noun {
        [] => object.is_empty(),
        [one] => STREAM_NOUNS.contains(&one.as_str()),
        [watch, party] => watch == "watch" && party == "party",
        _ => false,
    };
    named.then_some(action)
}

/// What `text` asks for under `phrase`: the phrase's words in order anywhere in
/// the line, then the command right after it. A line holds at most one.
///
/// A dropped "hey" (see [`SOFT_HEY`]) counts only at the start of the line, and only
/// with a command right after or nothing else said.
pub fn parse(text: &str, phrase: &WakePhrase) -> Parsed {
    let words = unglue(words(text), phrase);
    let n = phrase.0.len();
    let Some(end) = (0..(words.len() + 1).saturating_sub(n)).find(|&i| {
        phrase
            .0
            .iter()
            .enumerate()
            .all(|(k, want)| close_enough(&words[i + k], want))
    }) else {
        return soft_start(&words, phrase, text);
    };
    let rest = &words[end + n..];
    if rest.iter().all(|w| FILLERS.contains(&w.as_str())) {
        return Parsed::Wake;
    }
    command(rest, text)
}

/// The phrase with a dropped "hey", at the start of a line after any lead-ins.
fn soft_start(words: &[String], phrase: &WakePhrase, raw: &str) -> Parsed {
    if phrase.0.first().map(String::as_str) != Some("hey") {
        return Parsed::None;
    }
    let lead = words
        .iter()
        .take_while(|w| LEAD_INS.contains(&w.as_str()))
        .count();
    let tail = &phrase.0[1..];
    let at = &words[lead..];
    let soft = at.first().is_some_and(|w| SOFT_HEY.contains(&w.as_str()));
    let rest_matches = at.len() > tail.len()
        && tail
            .iter()
            .zip(&at[1..])
            .all(|(want, heard)| close_enough(heard, want));
    if !soft || !rest_matches {
        return Parsed::None;
    }
    let rest = &at[1 + tail.len()..];
    if rest.iter().all(|w| FILLERS.contains(&w.as_str())) {
        return Parsed::Wake;
    }
    command(rest, raw)
}

/// Per speaker: who said only the phrase and until when, and when each last gave a command.
#[derive(Debug, Default)]
pub struct Listening {
    armed: HashMap<(uuid::Uuid, crate::ids::UserId), i64>,
    last: HashMap<(uuid::Uuid, crate::ids::UserId), i64>,
}

impl Listening {
    /// The command `text` gives, said by `who` in `session` at `at`, after the phrase, an earlier wake and the cooldown;
    /// [`Parsed::Wake`] when the line only armed the speaker.
    pub fn hear(
        &mut self,
        (session, who): (uuid::Uuid, crate::ids::UserId),
        at: i64,
        text: &str,
        phrase: &WakePhrase,
    ) -> Parsed {
        let key = (session, who);
        let parsed = match parse(text, phrase) {
            Parsed::Wake => {
                self.armed.insert(key, at + ARM_MS);
                return Parsed::Wake;
            }
            Parsed::None if self.armed.get(&key).is_some_and(|&until| at <= until) => {
                command(&words(text), text)
            }
            other => other,
        };
        if parsed == Parsed::None {
            return parsed;
        }
        self.armed.remove(&key);
        if self
            .last
            .get(&key)
            .is_some_and(|&last| at - last < COOLDOWN_MS)
        {
            return Parsed::None;
        }
        self.last.insert(key, at);
        parsed
    }

    /// Forgets wakes and cooldowns that ran out before `now`.
    pub fn prune(&mut self, now: i64) {
        self.armed.retain(|_, until| *until + LINE_LAG_MS >= now);
        self.last
            .retain(|_, at| now - *at < COOLDOWN_MS + LINE_LAG_MS);
    }
}

#[cfg(test)]
mod benchmark;
#[cfg(test)]
mod tests;
