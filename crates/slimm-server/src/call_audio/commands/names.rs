// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who a heard name could mean. Speech turns names into near misses, so this lists everyone it
//! could plausibly be, best first, and never decides.

use unicode_normalization::UnicodeNormalization;

use super::{edits, words};
use crate::hidden_chars::fold_name;
use crate::ids::UserId;

/// The most people offered for one name.
const MAX_FOUND: usize = 5;
const MIN_PART_LETTERS: usize = 3;
const LONG_NAME_LETTERS: usize = 8;
/// Fewer consonants than this fit too many names.
const MIN_SOUNDS: usize = 3;
const CYRILLIC: &str = "авекмнорстухіјѕһԁԛԝӏ";
const CYRILLIC_AS: &str = "abekmhopctyxijshdqwl";
const GREEK: &str = "αβεικνορτυχ";
const GREEK_AS: &str = "abeikvoptux";

/// One person and every name they could be called by.
#[derive(Debug, Clone)]
pub struct Person {
    pub id: UserId,
    pub names: Vec<String>,
}

/// The people a name could mean, best match first.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Found {
    pub ids: Vec<UserId>,
    /// More people matched than `ids` holds.
    pub more: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Tier {
    Whole,
    Part,
    Near,
    /// Spelled differently but sounding alike, as "Gene Luke" for Jean-Luc.
    Sound,
}

/// The people in `people` whose names `heard` could be, at most five.
pub fn match_people(heard: &str, people: &[Person]) -> Found {
    let heard = squash(&letters(heard));
    let mut hits: Vec<(Tier, usize)> = Vec::new();
    if !heard.is_empty() {
        for (at, person) in people.iter().enumerate() {
            let best = person
                .names
                .iter()
                .filter_map(|name| tier_of(&heard, name))
                .min();
            hits.extend(best.map(|tier| (tier, at)));
        }
    }
    hits.sort();
    Found {
        more: hits.len() > MAX_FOUND,
        ids: hits
            .iter()
            .take(MAX_FOUND)
            .map(|(_, at)| people[*at].id)
            .collect(),
    }
}

fn tier_of(heard: &str, name: &str) -> Option<Tier> {
    let words = letters(name);
    let whole = squash(&words);
    if whole.is_empty() {
        return None;
    }
    if heard == whole {
        return Some(Tier::Whole);
    }
    let parts = part_forms(&words);
    if heard.chars().count() >= MIN_PART_LETTERS && parts.iter().any(|part| part == heard) {
        return Some(Tier::Part);
    }
    let near = |form: &String| near_enough(heard, form);
    if near(&whole) || parts.iter().any(near) {
        return Some(Tier::Near);
    }
    let sounded = sounds(heard);
    (sounded.len() >= MIN_SOUNDS && sounded == sounds(&whole)).then_some(Tier::Sound)
}

/// The consonants of a name as English speakers say them, with letters that sound alike made one.
fn sounds(name: &str) -> String {
    let plain = name
        .replace("ph", "f")
        .replace("ck", "k")
        .replace("ge", "je")
        .replace("gi", "ji")
        .replace("ce", "se")
        .replace("ci", "si");
    let mut found = String::new();
    for c in plain.chars() {
        let sound = match c {
            'c' | 'q' => 'k',
            'z' => 's',
            'a' | 'e' | 'i' | 'o' | 'u' | 'y' | 'h' | 'w' => continue,
            other => other,
        };
        if !found.ends_with(sound) {
            found.push(sound);
        }
    }
    found
}

/// Every run of whole words short of all of them, and the name without its digits.
fn part_forms(words: &[String]) -> Vec<String> {
    let mut forms = Vec::new();
    for from in 0..words.len() {
        for to in from + 1..=words.len() {
            if to - from < words.len() {
                forms.push(squash(&words[from..to]));
            }
        }
    }
    let undigited: Vec<String> = words
        .iter()
        .map(|w| {
            w.chars()
                .filter(|c| !c.is_ascii_digit())
                .collect::<String>()
        })
        .collect();
    forms.push(squash(&undigited));
    forms.retain(|form| !form.is_empty());
    forms
}

fn near_enough(heard: &str, form: &str) -> bool {
    let (a, b) = (heard.chars().count(), form.chars().count());
    if a < MIN_PART_LETTERS || b < MIN_PART_LETTERS {
        return false;
    }
    let allowed = if a >= LONG_NAME_LETTERS && b >= LONG_NAME_LETTERS {
        2
    } else {
        1
    };
    edits(heard, form) <= allowed
}

fn squash(words: &[String]) -> String {
    words.concat()
}

/// `text` as a person would read it, in lowercase words of plain Latin letters where it can be.
fn letters(text: &str) -> Vec<String> {
    let plain: String = fold_name(text)
        .nfd()
        .filter(|c| !unicode_normalization::char::is_combining_mark(*c))
        .map(look_alike)
        .collect();
    words(&plain)
}

fn look_alike(c: char) -> char {
    [(CYRILLIC, CYRILLIC_AS), (GREEK, GREEK_AS)]
        .iter()
        .find_map(|(from, to)| {
            from.chars()
                .position(|f| f == c)
                .and_then(|at| to.chars().nth(at))
        })
        .unwrap_or(c)
}

#[cfg(test)]
mod tests;
