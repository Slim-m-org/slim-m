// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! "kick NAME" and "timeout NAME (for N minutes)": reads the words after the wake phrase into an
//! act and the name that was heard. Nothing here acts or looks anyone up; it only offers.

/// The longest name kept, in characters.
const MAX_NAME_CHARS: usize = 64;
/// The most words a name may take; more is a sentence, not a name.
const MAX_NAME_WORDS: usize = 6;
/// A timeout by voice with no length said, and its limits, in minutes.
const DEFAULT_MINUTES: u32 = 5;
const MAX_MINUTES: u32 = 60;
/// What follows "kick NAME" without being part of the name.
const KICK_TAILS: [&[&str]; 6] = [
    &["please"],
    &["now"],
    &["out"],
    &["from", "the", "call"],
    &["from", "this", "call"],
    &["from", "call"],
];
const TIMEOUT_TAILS: [&str; 2] = ["please", "now"];
const MINUTE_UNITS: [&str; 4] = ["minute", "minutes", "min", "mins"];
const HOUR_UNITS: [&str; 2] = ["hour", "hours"];
const UNREADABLE_UNITS: [&str; 4] = ["day", "days", "week", "weeks"];
const ONES: [&str; 19] = [
    "one",
    "two",
    "three",
    "four",
    "five",
    "six",
    "seven",
    "eight",
    "nine",
    "ten",
    "eleven",
    "twelve",
    "thirteen",
    "fourteen",
    "fifteen",
    "sixteen",
    "seventeen",
    "eighteen",
    "nineteen",
];
const TENS: [&str; 5] = ["twenty", "thirty", "forty", "fifty", "sixty"];

/// What a spoken order asks for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Act {
    /// Remove from the call only.
    Eject,
    TimeOut {
        seconds: u32,
    },
}

/// An act and the name as it was heard, words joined by spaces.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Order {
    pub act: Act,
    pub name: String,
}

/// The order in `rest`, the words after the phrase, or `None` when it is something else said.
pub(super) fn order(rest: &[String]) -> Option<Order> {
    let words: Vec<&str> = rest.iter().map(String::as_str).collect();
    match words.as_slice() {
        ["kick", args @ ..] => kick(args),
        ["timeout", args @ ..] | ["time", "out", args @ ..] => time_out(args),
        _ => None,
    }
}

fn kick(args: &[&str]) -> Option<Order> {
    let mut name = match args {
        ["out", rest @ ..] => rest,
        _ => args,
    };
    while let Some(tail) = KICK_TAILS.iter().find(|tail| name.ends_with(tail)) {
        name = &name[..name.len() - tail.len()];
    }
    if name.first() == Some(&"off") {
        return None;
    }
    Some(Order {
        act: Act::Eject,
        name: name_of(name)?,
    })
}

fn time_out(args: &[&str]) -> Option<Order> {
    let mut args = args;
    while let Some((last, head)) = args.split_last() {
        if !TIMEOUT_TAILS.contains(last) {
            break;
        }
        args = head;
    }
    let (name, minutes) = split_length(args)?;
    Some(Order {
        act: Act::TimeOut {
            seconds: minutes * 60,
        },
        name: name_of(name)?,
    })
}

/// The name and the minutes in a timeout's words.
fn split_length<'a>(args: &'a [&'a str]) -> Option<(&'a [&'a str], u32)> {
    if let Some(at) = args.iter().rposition(|w| *w == "for")
        && at > 0
        && at + 1 < args.len()
    {
        return Some((&args[..at], minutes(&args[at + 1..], false)));
    }
    if args.first() == Some(&"for") {
        return None;
    }
    for take in [3, 2] {
        let Some(at) = args.len().checked_sub(take).filter(|at| *at > 0) else {
            continue;
        };
        if let Some(found) = measured(&args[at..], true) {
            return Some((&args[..at], found));
        }
    }
    Some((args, DEFAULT_MINUTES))
}

fn name_of(words: &[&str]) -> Option<String> {
    if words.is_empty() || words.len() > MAX_NAME_WORDS {
        return None;
    }
    Some(words.join(" ").chars().take(MAX_NAME_CHARS).collect())
}

/// The length in `words` as minutes, 5 when it cannot be read.
fn minutes(words: &[&str], strict: bool) -> u32 {
    measured(words, strict).unwrap_or(DEFAULT_MINUTES)
}

/// `words` as minutes within 1 to 60, or `None` when they are not a length.
/// Strict means the words must be exactly a number and a unit; loose reads any hour phrase as 60.
fn measured(words: &[&str], strict: bool) -> Option<u32> {
    if matches!(words, ["half", "hour"] | ["half", "an", "hour"]) {
        return Some(30);
    }
    if !strict {
        if words.iter().any(|w| UNREADABLE_UNITS.contains(w)) {
            return None;
        }
        if words.iter().any(|w| HOUR_UNITS.contains(w)) {
            return Some(MAX_MINUTES);
        }
        if let [unit] = words
            && MINUTE_UNITS.contains(unit)
        {
            return Some(4);
        }
    }
    match words.split_last() {
        Some((unit, count)) if HOUR_UNITS.contains(unit) => count_of(count).map(|_| MAX_MINUTES),
        Some((unit, count)) if MINUTE_UNITS.contains(unit) => {
            Some(count_of(count)?.clamp(1, MAX_MINUTES))
        }
        _ if strict => None,
        _ => Some(count_of(words)?.clamp(1, MAX_MINUTES)),
    }
}

/// A number in digits, "a"/"an", or words from one to sixty.
fn count_of(words: &[&str]) -> Option<u32> {
    match words {
        [one] if one.chars().all(|c| c.is_ascii_digit()) => Some(one.parse().unwrap_or(u32::MAX)),
        ["a" | "an"] => Some(1),
        [word] => small(word),
        [tens, ones] => {
            let tens = TENS.iter().position(|t| t == tens)? as u32 * 10 + 20;
            let ones = small(ones).filter(|n| *n < 10)?;
            (tens < 60).then_some(tens + ones)
        }
        _ => None,
    }
}

fn small(word: &str) -> Option<u32> {
    if let Some(at) = ONES.iter().position(|w| *w == word) {
        return Some(at as u32 + 1);
    }
    TENS.iter()
        .position(|t| *t == word)
        .map(|at| at as u32 * 10 + 20)
}

#[cfg(test)]
mod measured;
#[cfg(test)]
mod tests;
