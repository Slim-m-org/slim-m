// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Names and texts as Discord takes them.

use crate::arrange::Arrange as _;
use crate::hidden_chars::{is_hidden_char, one_line};

/// Behind everybody's name who did not link an account, so that nobody passes for somebody there.
const FROM_HERE: &str = " (slim-m)";
const NAME_MOST: usize = 80;
/// Discord counts characters; counting as UTF-16 does is never less.
const TEXT_MOST: usize = 2000;
pub(super) const PARTS_MOST: usize = 5;
const REST: &str = "\n-# The rest is in the Space.";
/// Room for closing and opening a block of code again.
const FENCE_ROOM: usize = 40;

/// Words Discord refuses in a webhook's name get a hyphen after their third letter.
fn allowed(name: &str) -> String {
    let lower = name.to_ascii_lowercase();
    let found = ["discord", "clyde"].into_iter();
    let found = found.flat_map(|word| lower.match_indices(word));
    let mut at: Vec<usize> = found.map(|(at, _)| at + 3).collect();
    at.arrange();
    let mut allowed = name.to_owned();
    for at in at.into_iter().rev() {
        allowed.insert(at, '-');
    }
    allowed
}

fn cut(text: &str, most: usize) -> String {
    let mut left = most;
    let fits = |c: &char| {
        let fits = c.len_utf16() <= left;
        left = left.saturating_sub(if fits { c.len_utf16() } else { left });
        fits
    };
    text.chars().take_while(fits).collect()
}

fn plain(name: &str) -> String {
    let name: String = one_line(name)
        .chars()
        .filter(|c| !is_hidden_char(*c))
        .collect();
    match allowed(name.trim()) {
        empty if empty.is_empty() => "Somebody".to_owned(),
        name => name,
    }
}

/// How somebody without a linked account is called there.
pub(super) fn name_from_here(name: &str) -> String {
    let most = NAME_MOST - FROM_HERE.len();
    format!("{}{FROM_HERE}", cut(&plain(name), most).trim_end())
}

/// How somebody is called who has that name there already.
pub(super) fn name_there(name: &str) -> String {
    cut(&plain(name), NAME_MOST).trim_end().to_owned()
}

/// Somebody hid these words, and a cut in between would show them.
fn without_spoilers(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some((before, hidden)) = rest.split_once("||") {
        out.push_str(before);
        let Some((_, after)) = hidden.split_once("||") else {
            out.push_str("||");
            rest = hidden;
            continue;
        };
        out.push_str("[spoiler]");
        rest = after;
    }
    out + rest
}

/// A piece of somebody's words on one line, for a quote.
pub(super) fn excerpt(text: &str) -> String {
    let line = without_spoilers(&one_line(text));
    let short = cut(&line, 80);
    match short.len() < line.len() {
        true => format!("{}...", short.trim_end()),
        false => short,
    }
}

/// A text in at most five messages, cut where a line or word ends. A block of code that is
/// cut is closed and opened again.
pub(super) fn parts(text: &str) -> Vec<String> {
    let mut parts = Vec::new();
    let mut rest = text.trim().to_owned();
    while rest.encode_utf16().count() > TEXT_MOST {
        let is_last = parts.len() + 1 == PARTS_MOST;
        let room = TEXT_MOST - FENCE_ROOM - if is_last { REST.len() } else { 0 };
        let head = cut(&rest, room);
        let at = [head.rfind('\n'), head.rfind(' ')];
        let at = at.into_iter().flatten().find(|at| *at > head.len() / 2);
        let at = at.unwrap_or(head.len());
        let mut part = rest[..at].to_owned();
        let mut next = rest[at..].trim_start_matches([' ', '\n']).to_owned();
        if let Some(fence) = open_fence(&part) {
            part.push_str("\n```");
            next = format!("{fence}\n{next}");
        }
        if is_last {
            part.push_str(REST);
            parts.push(part);
            return parts;
        }
        parts.push(part);
        rest = next;
    }
    if !rest.is_empty() || parts.is_empty() {
        parts.push(rest);
    }
    parts
}

/// How the block of code began that is still open at the end.
fn open_fence(text: &str) -> Option<String> {
    let mut open: Option<&str> = None;
    for (at, _) in text.match_indices("```") {
        open = match open {
            Some(_) => None,
            None => Some(&text[at + 3..]),
        };
    }
    let language = open?.split('\n').next().unwrap_or("");
    let is_word = language.len() <= 20 && language.chars().all(|c| c.is_ascii_alphanumeric());
    Some(format!("```{}", if is_word { language } else { "" }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nobody_passes_for_somebody_there() {
        assert_eq!(name_from_here("Ann"), "Ann (slim-m)");
        assert_eq!(name_from_here("Discord Staff"), "Dis-cord Staff (slim-m)");
        assert_eq!(name_from_here("\u{202e}clyde\u{200b}"), "cly-de (slim-m)");
        assert_eq!(name_from_here(" \u{200b} "), "Somebody (slim-m)");
        let long = name_from_here(&"x".repeat(300));
        assert!(long.ends_with(" (slim-m)") && long.chars().count() == 80);
        let wide = name_from_here(&"\u{1f600}".repeat(60));
        assert!(wide.encode_utf16().count() <= 80 && wide.ends_with(" (slim-m)"));
    }

    #[test]
    fn a_quote_never_shows_what_was_hidden() {
        let long = format!("so ||{} the end|| yes", "x".repeat(90));
        assert_eq!(excerpt(&long), "so [spoiler] yes");
        assert_eq!(excerpt("a ||b|| c ||d|| e"), "a [spoiler] c [spoiler] e");
        assert_eq!(excerpt("a ||\nb|| c || d"), "a [spoiler] c || d");
        assert_eq!(excerpt("a || b"), "a || b");
    }

    #[test]
    fn a_short_text_is_one_part_and_an_empty_one_too() {
        assert_eq!(parts("hi"), ["hi"]);
        assert_eq!(parts(""), [""]);
        assert_eq!(parts(&"x".repeat(2000)).len(), 1);
    }

    #[test]
    fn a_long_text_is_cut_between_words_and_loses_nothing() {
        let text = "word ".repeat(900);
        let parts = parts(&text);
        assert!(parts.iter().all(|p| p.encode_utf16().count() <= TEXT_MOST));
        let words: usize = parts.iter().map(|p| p.split_whitespace().count()).sum();
        assert_eq!((parts.len(), words), (3, 900));
    }

    #[test]
    fn a_text_longer_than_five_messages_says_that_there_is_more() {
        let parts = parts(&"x".repeat(20_000));
        assert_eq!(parts.len(), PARTS_MOST);
        assert!(parts[4].ends_with(REST) && parts[4].len() <= TEXT_MOST);
    }

    #[test]
    fn a_cut_block_of_code_stays_code() {
        let parts = parts(&format!("```rust\n{}\n```", "let a = 1;\n".repeat(300)));
        assert!(parts.len() > 1);
        assert!(
            parts
                .iter()
                .all(|p| p.starts_with("```rust\n") && p.ends_with("```"))
        );
    }
}
